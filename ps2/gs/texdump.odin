#+build !wasi
// PS_TEXTURE_DUMP=<dir>: every texture the GPU GS samples, written once as
// <dir>/<image>-<clut>-<psm>-<w>x<h>.png (the naming psxstack, MIT, gives
// PS1 dumps), with a row in <dir>/index.tsv. A texture pack (texpack.odin)
// looks textures up by the same name, through the same hooks. The two hashes are kept apart, so one
// image under two palettes shares the first; the row's uv extent, the
// texels the draws sampled, lets a pack replace part of an atlas.
//
// The GPU GS keeps local memory on the GPU alone, so the dump keeps a copy
// on the CPU: vram, the software GS's local memory, which the GPU GS does
// not use otherwise (hw_download overwrites it whole). hw_upload stores
// each transfer's pixels into it and clut_load runs its software half, so
// clut holds the CLUT. Pages written by a draw or a local copy since their
// last upload are not in it: hw_flush_upload records the seq of the upload
// it marks, and a page whose page_seq moved past that is a render target,
// never dumped, as is a texture whose CLUT came from one. No movie frame is:
// nothing is dumped in the IPU decode window (mem/ipu_decode.odin), nor
// from pages uploaded in it until other pixels replace them.
//
// Each upload is hashed once, into a tag per page it wrote; a bind looks
// the texture up by its key and its pages' tags (and its CLUT entries),
// and only a texture not seen with those reads its texels from vram and
// hashes them. Jak re-uploads its textures every frame: the same bytes
// give the same tags, so a re-upload costs one hash of the upload.
package ps2_gs

import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "ps:core"
import mem "../mem"

// The textures already seen at a bind: by key, the page seq and CLUT load
// count they were last looked up at.
@(private)
Tdump_Key :: struct {
	psm, tbp, tbw, w, h, cpsm, csa: u32,
}

@(private)
Tdump_Seen :: struct {
	seq, clut_gen: u64,
	at:            int, // its texture in tdump.texs; -1 when skipped
}

// A texture dumped this run (written at quit, with the uv extent its draws
// sampled) or found already on disk.
@(private)
Tdump_Tex :: struct {
	image, clut:  u64,
	psm, w, h:    u32,
	max_a:        u32,
	tex0, texa:   u64,
	lo, hi:       [2]f32, // texels sampled: lo is +max until a draw
	new:          bool,
	done:         bool, // the dump has written it or found its file
	// The pack's replacement: its offset in tpack.buf, or 0 until its first
	// bind looks, TPACK_NONE for none, TPACK_FULL for one with no room; and
	// k of its 2^k scale.
	pack, shift:  u32,
}

@(private)
tdump: struct {
	dir:        string,
	index:      ^os.File,
	// Per page: the seq hw_flush_upload gave its last upload, the content
	// tag of the uploads since a whole-page one, the tag of the last
	// whole-page one, and whether it holds a movie frame: written in the
	// IPU decode window, and not since by other pixels outside it (a movie's
	// last frame stays up, uploaded again, after the decodes end).
	up_seq:     [PAGES]u64,
	tag:        [PAGES]u64,
	whole:      [PAGES]u64,
	movie:      [PAGES]bool,
	// The transfer being hashed, as hw_upload gets it in pieces.
	xh:         ^xxhash.XXH3_state,
	tick:       u64, // tags a page mid-transfer: no bind sees it twice
	// CLUT entries, 16 a bit, loaded from a render target; and loads so far.
	clut_rt:    u32,
	clut_gen:   u64,
	seen:       map[Tdump_Key]Tdump_Seen,
	fast:       map[u64]int, // a texture's key, page tags and CLUT hash: its texs entry
	by_name:    map[[2]u64]int, // (image, clut): its texs entry
	texs:       [dynamic]Tdump_Tex,
	cur:        int, // the bound texture's texs entry, -1 when not dumped
	raw:        [dynamic]u8, // image hash input: header, texels
	rgba:       [dynamic]u32,
	files:      int,
	// Binds in the IPU decode window or of movie pages, per (psm, w, h): a
	// texture the game binds during a movie, lost to the window, shows here.
	movie_skip: map[[3]u32]int,
	rt_skip:    int,
	big_skip:   int,
	frame:      u64, // vblanks so far: the one cost counts
	// Binds whose texels or CLUT were hashed again (not in fast) this
	// vblank, and the most in one vblank.
	rehash:     int,
	rehash_max: int,
	rehash_at:  u64,
	cost:       time.Duration,
	worst:      time.Duration,
	worst_at:   u64,
}

// Mixes the parts of the lookup key (not the id: that is XXH3).
@(private)
tdump_mix :: #force_inline proc(a, b: u64) -> u64 {
	h := (a ~ b) * 0x9e3779b97f4a7c15
	return h ~ (h >> 29)
}

// Turn the dump on, writing into dir. The host calls it once at start,
// after hw_init.
tex_dump_init :: proc(dir: string) -> bool {
	if !hw_on {
		fmt.eprintln("texture dump: the GPU GS only (not with SW=1)")
		return false
	}
	if err := os.make_directory_all(dir); err != nil && !os.exists(dir) {
		fmt.eprintln("texture dump: cannot make", dir, err)
		return false
	}
	path := fmt.tprintf("%s/index.tsv", dir)
	fresh := !os.exists(path)
	f, err := os.open(path, {.Write, .Create, .Append}, os.Permissions_Read_All + {.Write_User})
	if err != nil {
		fmt.eprintln("texture dump: cannot open", path, err)
		return false
	}
	if fresh {os.write_string(f, "image\tclut\tpsm\tw\th\tmax_alpha\ttex0\ttexa\tu0\tv0\tu1\tv1\n")}
	tdump.dir = strings.clone(dir) // dir is in the temp arena, freed each vblank
	tdump.index = f
	tdump_start()
	tex_dump_on = true
	return true
}

// The hooks start (tex_dump_init or tex_pack_init, once each at most).
@(private)
tdump_start :: proc() {
	if tex_hook_on {return}
	tdump.cur = -1
	tdump.xh, _ = xxhash.XXH3_create_state()
	tex_hook_on = true
}

// At quit: an index row per file written this run, with the uv extent its
// draws sampled (texels, u1 v1 exclusive; 0 0 0 0 when none drew), then the
// summary.
tex_dump_print :: proc() {
	if !tex_hook_on {return}
	tex_dump_frame()
	if tex_pack_on {tpack_print()}
	if !tex_dump_on {return}
	for e in tdump.texs {
		if !e.new {continue}
		uv: [4]u32
		if e.lo.x <= e.hi.x {
			uv = {u32(e.lo.x), u32(e.lo.y), min(u32(e.hi.x) + 1, e.w), min(u32(e.hi.y) + 1, e.h)}
		}
		fmt.fprintf(tdump.index, "%s\t%s\t%02x\t%d\t%d\t%d\t%016x\t%016x\t%d\t%d\t%d\t%d\n", tdump_hex(e.image), tdump_hex(e.clut),
			e.psm, e.w, e.h, e.max_a, e.tex0, e.texa, uv[0], uv[1], uv[2], uv[3])
	}
	movie := 0
	for _, n in tdump.movie_skip {movie += n}
	fmt.eprintf("texdump: %d files, %d textures seen; binds skipped: %d render target, %d movie, %d over 1024; worst vblank %.3f ms at vblank %d\n",
		tdump.files, len(tdump.texs), tdump.rt_skip, movie, tdump.big_skip,
		time.duration_milliseconds(tdump.worst), tdump.worst_at)
	keys, _ := slice.map_keys(tdump.movie_skip, context.temp_allocator)
	slice.sort_by(keys, proc(a, b: [3]u32) -> bool {return a[0] != b[0] ? a[0] < b[0] : a[1] != b[1] ? a[1] < b[1] : a[2] < b[2]})
	for k in keys {fmt.eprintf("texdump: movie skipped psm %02x %dx%d: %d binds\n", k[0], k[1], k[2], tdump.movie_skip[k])}
	os.close(tdump.index)
}

// A name's hash: 16 hex digits, or 0 (the CLUT of a direct-colour texture).
@(private)
tdump_hex :: proc(h: u64) -> string {
	return h == 0 ? "0" : fmt.tprintf("%016x", h)
}

// A primitive's vertices drawn with the bound texture: widen its uv extent,
// in texels inside the texture (a repeat past it counts as the whole).
@(private)
tdump_uv :: proc(vs: []Hw_Vert, fst: bool) {
	if tdump.cur < 0 {return}
	t0 := time.tick_now()
	defer tdump_time(t0)
	e := &tdump.texs[tdump.cur]
	tw, th := f32(e.w), f32(e.h)
	for v in vs {
		uv := fst ? [2]f32{v.s, v.t} : [2]f32{v.s / v.q * tw, v.t / v.q * th}
		uv = {clamp(uv.x, 0, tw - 1), clamp(uv.y, 0, th - 1)}
		e.lo, e.hi = [2]f32{min(e.lo.x, uv.x), min(e.lo.y, uv.y)}, [2]f32{max(e.hi.x, uv.x), max(e.hi.y, uv.y)}
	}
}

// The dump's time is counted per vblank (the host calls this at each); the
// worst is kept.
tex_dump_frame :: proc() {
	if mem.ipu_decode_left != 0 {mem.ipu_decode_left -= 1}
	if tdump.cost > tdump.worst {tdump.worst, tdump.worst_at = tdump.cost, tdump.frame}
	if tdump.rehash > tdump.rehash_max {tdump.rehash_max, tdump.rehash_at = tdump.rehash, tdump.frame}
	if tex_pack_on {tpack_frame()}
	tdump.cost, tdump.rehash = 0, 0
	tdump.frame += 1
}

@(private)
tdump_time :: proc(t: time.Tick) {
	tdump.cost += time.tick_since(t)
}

// Pixels start.. of the transfer (psm, bp, bw, x0, y0, w), one word each, as
// hw_upload gets them: into vram, and into the transfer's hash. Pages the
// pieces write are tagged with a new tick, so no bind mid-transfer takes an
// older lookup; the last piece gives them their tags.
@(private)
tdump_upload :: proc(psm, bp, bw, x0, y0, w, start: u32, px: []u32) {
	if len(px) == 0 {return}
	t0 := time.tick_now()
	defer tdump_time(t0)
	if start == 0 {
		xxhash.XXH3_64_reset_with_seed(tdump.xh, u64(psm) | u64(bp) << 8 | u64(bw) << 24 | u64(x0) << 32 | u64(y0) << 44 | u64(w) << 56)
	}
	for v, i in px {
		k := start + u32(i)
		write_raw(psm, bp, bw, (x0 + k % w) & 2047, (y0 + k / w) & 2047, v)
	}
	xxhash.XXH3_64_update(tdump.xh, slice.to_bytes(px))
	end := start + u32(len(px))
	span := rect_pages(psm, bp, bw, x0, y0 + start / w, w, (end - 1) / w - start / w + 1)
	tdump.tick += 1
	in_window := mem.ipu_decode_left != 0
	for i in 0 ..< span[1] {
		p := (span[0] + i) % PAGES
		tdump.tag[p] = tdump_mix(tdump.tag[p], tdump.tick)
		tdump.movie[p] ||= in_window
	}
	if end != xfer.w * xfer.h {return}
	// The whole transfer: pages it covers take a tag of its hash and their
	// place in it, the same at every upload of the same pixels; pages it
	// writes in part mix it into what they held.
	h := u64(xxhash.XXH3_64_digest(tdump.xh))
	all := rect_pages(psm, bp, bw, x0, y0, w, xfer.h)
	for i in 0 ..< all[1] {
		p := (all[0] + i) % PAGES
		tdump.tag[p] = tdump_mix(tdump.tag[p], h)
	}
	// Whole pages: formats that write every bit of a page they cover, a
	// page-aligned base, and the rect inside the buffer.
	switch psm {
	case PSMCT32, PSMZ32, PSMCT16, PSMCT16S, PSMZ16, PSMZ16S, PSMT8, PSMT4:
	case: return
	}
	pw, ph := page_dims(psm)
	if bp % 32 != 0 || bw * 64 % pw != 0 || x0 + w > bw * 64 || y0 + xfer.h > 2048 {return}
	per_row := bw * 64 / pw
	for cy in (y0 + ph - 1) / ph ..< (y0 + xfer.h) / ph {
		for cx in (x0 + pw - 1) / pw ..< (x0 + w) / pw {
			n := cy * per_row + cx
			p := (bp / 32 + n) % PAGES
			tdump.tag[p] = tdump_mix(h, u64(n) + 1)
			if tdump.tag[p] != tdump.whole[p] {tdump.movie[p] = in_window}
			tdump.whole[p] = tdump.tag[p]
		}
	}
}

// hw_flush_upload marked span with seq for an upload.
@(private)
tdump_flushed :: proc(span: [2]u32) {
	for i in 0 ..< span[1] {tdump.up_seq[(span[0] + i) % PAGES] = hw.seq}
}

// A page last written by a draw, a local copy or a restore (not an upload).
@(private)
tdump_page_out :: #force_inline proc(p: u32) -> bool {
	return hw.page_seq[p] != tdump.up_seq[p]
}

// clut_load's entries base..base+n, read from the pages of src: whether
// they came from a render target.
tdump_clut :: proc(cpsm, cbp, cbw, cou, cov: u32, csm2: bool, n, base: u32) {
	tdump.clut_gen += 1
	src := csm2 ? rect_pages(cpsm, cbp, cbw, cou * 16, cov, n, 1) : [2]u32{cbp / 32, (cbp + 3) / 32 - cbp / 32 + 1}
	out := false
	for i in 0 ..< src[1] {out ||= tdump_page_out((src[0] + i) % PAGES)}
	for g in base / 16 ..< (base + n + 15) / 16 {
		bit := u32(1) << (g % 32)
		if out {tdump.clut_rt |= bit} else {tdump.clut_rt &~= bit}
	}
}

// Native bits of a texel, packed as the format's transfer packs them.
@(private)
tdump_pack :: proc(psm: u32, raw: ^[dynamic]u8, v: u32, odd: bool) {
	switch psm_bits(psm) {
	case 32: append(raw, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	case 24: append(raw, u8(v), u8(v >> 8), u8(v >> 16))
	case 16: append(raw, u8(v), u8(v >> 8))
	case 8:  append(raw, u8(v))
	case:
		if odd {
			raw[len(raw) - 1] |= u8(v) << 4
		} else {
			append(raw, u8(v & 15))
		}
	}
}

// The bound texture of c, at a bind hw_state looks its decoded copy up
// at; tex is its page span. Returns the offset in tpack.buf of its pack
// replacement and k of its 2^k scale, or offset 0 for none.
@(private)
tdump_bind :: proc(c: ^Ctx, tex: [2]u32) -> (off, k: u32) {
	t0 := time.tick_now()
	defer tdump_time(t0)
	t := &c.tex
	tdump.cur = -1
	// In the IPU decode window (mem/ipu_decode.odin) a bind may sample a
	// movie frame: none is dumped, nor marked seen, so a texture bound
	// again after the window is looked at then. A pack still replaces a
	// texture bound there that is not on a movie page (below).
	window := mem.ipu_decode_left != 0
	if window {
		tdump.movie_skip[{t.psm, t.w, t.h}] += 1
		if !tex_pack_on {return}
	}
	pal := psm_bits(t.psm) <= 8
	key := Tdump_Key{psm = t.psm, tbp = t.tbp, tbw = t.tbw, w = t.w, h = t.h}
	if pal {key.cpsm, key.csa = t.cpsm, t.csa}
	now := Tdump_Seen{pages_seq(tex), pal ? tdump.clut_gen : 0, -1}
	if s, ok := tdump.seen[key]; !window && ok && s.seq == now.seq && s.clut_gen == now.clut_gen {
		return tdump_found(s.at, t, false)
	}
	at := -1
	defer if !window {tdump.seen[key] = Tdump_Seen{now.seq, now.clut_gen, at}}
	if t.w > 1024 || t.h > 1024 {
		tdump.big_skip += 1
		return
	}
	n: u32 = t.psm == PSMT8 || t.psm == PSMT8H ? 256 : 16
	first := t.csa * 16
	if pal {
		for g in first / 16 ..< (first + n) / 16 {
			if tdump.clut_rt & (1 << (g % 32)) != 0 {
				tdump.rt_skip += 1
				return
			}
		}
	}
	for i in 0 ..< tex[1] {
		p := (tex[0] + i) % PAGES
		if tdump.movie[p] {
			tdump.movie_skip[{t.psm, t.w, t.h}] += 1
			return
		}
		if tdump_page_out(p) {
			tdump.rt_skip += 1
			return
		}
	}
	// The CLUT entries the texture reads, at the width of their format.
	ce: [256 * 4]u8
	cn := 0
	if pal {
		for i in 0 ..< n {
			e := clut[(first + i) & 511]
			if t.cpsm == PSMCT32 || t.cpsm == PSMCT24 {
				ce[cn], ce[cn + 1], ce[cn + 2], ce[cn + 3] = u8(e), u8(e >> 8), u8(e >> 16), u8(e >> 24)
				cn += 4
			} else {
				ce[cn], ce[cn + 1] = u8(e), u8(e >> 8)
				cn += 2
			}
		}
	}
	clut_hash := pal ? u64(xxhash.XXH3_64_default(ce[:cn])) : 0
	f := tdump_mix(u64(t.psm) | u64(t.tbp) << 8 | u64(t.tbw) << 24 | u64(t.w) << 32 | u64(t.h) << 48, clut_hash)
	for i in 0 ..< tex[1] {f = tdump_mix(f, tdump.tag[(tex[0] + i) % PAGES])}
	if fat, ok := tdump.fast[f]; ok {
		at = fat
		return tdump_found(at, t, window)
	}
	// Not seen with these texels and CLUT: hashed again (a CLUT cycled
	// every frame pays this every frame).
	tdump.rehash += 1
	// The name (a texture pack looks textures up by it) is
	// <image>-<clut>-<psm>-<w>x<h>.png: psm two hex digits, w and h decimal,
	// and the hashes 16 hex digits each, or 0 for a direct-colour clut.
	//   image  XXH3-64, seed 0, of
	//            psm, w, h   u32 each, little-endian
	//            texels      row by row from (0, 0), each in its format's
	//                        native bits as a transfer packs them: 4, 3, 2
	//                        or 1 byte, or 4 bits, the low nibble first
	//   clut   XXH3-64, seed 0, of the 16 or 256 CLUT entries read from CSA,
	//          4 bytes each for a CT32/CT24 CLUT, 2 for CT16/CT16S,
	//          little-endian; 0 for direct-colour formats
	// Not of decoded RGBA, so TEXA and the alpha test do not change them.
	raw := &tdump.raw
	clear(raw)
	for v in ([3]u32{t.psm, t.w, t.h}) {append(raw, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))}
	for y in 0 ..< t.h {
		for x in 0 ..< t.w {tdump_pack(t.psm, raw, read_raw(t.psm, t.tbp, t.tbw, x, y), x & 1 != 0)}
	}
	image := u64(xxhash.XXH3_64_default(raw[:]))
	name := [2]u64{image, clut_hash}
	if nat, ok := tdump.by_name[name]; ok {
		at = nat
		tdump.fast[f] = at
		return tdump_found(at, t, window)
	}
	n_ctx := u32(ctx_key[1] >> 9) & 1
	append(&tdump.texs, Tdump_Tex{image = image, clut = clut_hash, psm = t.psm, w = t.w, h = t.h,
		tex0 = state.regs[0x06 + n_ctx], texa = state.regs[0x3b], lo = max(f32), hi = -max(f32)})
	at = len(tdump.texs) - 1
	tdump.fast[f], tdump.by_name[name] = at, at
	return tdump_found(at, t, window)
}

// The texture of texs entry at is bound, its texels in local memory: the
// dump writes it if not yet decided (never in the IPU decode window, where
// a texture is bound but not dumped), and the pack loads its replacement
// at its first bind. Returns tdump_bind's result.
@(private)
tdump_found :: proc(at: int, t: ^Tex, window: bool) -> (off, k: u32) {
	if at < 0 {return}
	e := &tdump.texs[at]
	if !window {
		tdump.cur = at
		if tex_dump_on && !e.done {tdump_write(e, t)}
	}
	if !tex_pack_on {return}
	if e.pack == 0 {e.pack, e.shift = tpack_load(e, t)}
	if e.pack == TPACK_FULL {tpack.full_binds += 1}
	if e.pack < TPACK_FIRST {return}
	return e.pack, e.shift
}

// Write the bound texture of entry e (its texels in local memory) to the
// dump, unless its file is there already.
@(private)
tdump_write :: proc(e: ^Tdump_Tex, t: ^Tex) {
	e.done = true
	path := fmt.tprintf("%s/%s-%s-%02x-%dx%d.png", tdump.dir, tdump_hex(e.image), tdump_hex(e.clut), e.psm, e.w, e.h)
	if os.exists(path) {return}
	max_a := tdump_rgba(t)
	if !core.png_write(path, slice.to_bytes(tdump.rgba[:]), int(t.w), int(t.h), 4) {
		fmt.eprintln("texture dump: png write failed:", path)
		return
	}
	tdump.files += 1
	e.max_a, e.new = max_a, true
}

// The bound texture of t into tdump.rgba, RGBA as the texture function
// reads it (R in the low byte), PS2 alpha (0x80 = 1.0) doubled and clamped
// to 255 (tex_pack_alpha_out); returns the largest PS2 alpha.
@(private)
tdump_rgba :: proc(t: ^Tex) -> (max_a: u32) {
	resize(&tdump.rgba, int(t.w * t.h))
	first := t.csa * 16
	for y in 0 ..< t.h {
		for x in 0 ..< t.w {
			raw := read_raw(t.psm, t.tbp, t.tbw, x, y)
			c: u32
			switch t.psm {
			case PSMCT32: c = raw
			case PSMCT24: c = raw | (t.aem && raw == 0 ? 0 : t.ta0) << 24
			case PSMCT16, PSMCT16S: c = expand16(t, raw)
			case:
				e := clut[(first + raw) & 511]
				c = t.cpsm == PSMCT32 ? e : expand16(t, e & 0xffff)
			}
			a := c >> 24
			max_a = max(max_a, a)
			tdump.rgba[y * t.w + x] = c & 0xffffff | tex_pack_alpha_out(a) << 24
		}
	}
	return
}
