#+build !wasi
// GS_CENSUS=1: a census of what a GPU GS drawing into render attachments
// (in place of today's storage buffer) would have to do, printed in the
// stats lines (STATS=1). Off, it costs one branch per pass end, per new
// state, per CLUT load, copy, upload, readback, scanout and save; nothing
// per primitive.
//
// A pass's primitives are walked when it ends (census_pass), read back
// from the mapped vertex ring. A primitive reads its frame or depth
// buffer (a reader) when the attachment's value must be fetched for it:
// color for blending, DATE, FBMSK, partial alpha-test writes, OWN and ZFB;
// depth for a depth test that is not ALWAYS (depth is kept as u32, which
// no depth format holds exactly) or an alpha test that keeps depth. In
// barrier mode a reader whose box meets the box of the primitives drawn
// since the last barrier needs a barrier first; the primitive just before
// it is skipped when the two share an edge (strips and fans), whose
// pixels never meet. Barriers are counted greedily that way.
//
// Writebacks: cz.dirty holds the pages drawn into since their target's
// last writeback, each by the target hw.owner names. A read of local
// memory (texture, CLUT, copy source, readback), a write to it (copy
// destination, upload), a draw to a dirty page in another layout (view),
// scanout or a save writes back every target dirty on its pages; the
// counts are of those events and of the targets they write back.
package ps2_gs

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"

census_on: bool

@(private)
Census_Why :: enum {Tex, Clut, Copy, Read, Upload, View, Scan, Save}

@(private)
Census_Box :: [4]i32 // x0, y0, x1, y1, inclusive

@(private)
CENSUS_EMPTY :: Census_Box{max(i32), max(i32), min(i32), min(i32)}

// Greedy barrier mode: b is the box drawn since the last barrier but for
// the last primitive, l.
@(private)
Census_Greedy :: struct {
	b, l: Census_Box,
	bars: u64,
}

@(private)
Census_Target :: struct {
	key, w, h: u32,
}

// The pass being walked.
@(private)
Census_Pass :: struct {
	all:      Census_Box,
	g, gc:    Census_Greedy, // all readers, color readers only
	prev:     [6][2]f32,
	nprev:    int,
	sidx:     u32,
	st:       Hw_State,
	zfb:      bool,
	prims:    u64,
}

@(private)
Census :: struct {
	dirty:                  Page_Set,
	v0:                     int,
	verts:                  [dynamic]Hw_Vert,
	frames:                 u64,
	wb, wb_ev:              [Census_Why]u64,
	passes, prims:          u64,
	readers, readers_c:     u64,
	meet, bars, bars_c:     u64,
	bar_max, bar_c_max:     u64,
	deep, deep_prims:       u64,
	deep_bars, deep_bars_c: u64,
	zfb:                    u64,
	fpsm, zpsm:             [5]u64, // CT32/Z32, 24, 16, 16S, other
	tgt:                    [64]Census_Target,
	ntgt:                   int,
	tgt_sum, tgt_max:       u64,
	mib_sum, mib_max:       f64,
}

@(private)
cz: Census

@(private)
CENSUS_DEEP :: 32 // primitives in a deep pass

// Write back every target dirty on span's pages (alias: only those laid
// out other than key).
@(private)
census_wb :: proc(why: Census_Why, span: [2]u32, key: u32 = 0, alias := false) {
	s := Span_Walk{span[0] % PAGES, span[1]}
	hit := false
	for s.n > 0 {
		w, m := span_next(&s)
		for d := cz.dirty[w] & m; d != 0; d &= d - 1 {
			bit := u64(intrinsics.count_trailing_zeros(d))
			if cz.dirty[w] & (1 << bit) == 0 {continue} // written back with an earlier page's target
			k := hw.owner[w * 64 + u32(bit)]
			if alias && k == key {continue}
			census_flush(k)
			cz.wb[why] += 1
			hit = true
		}
	}
	if hit {cz.wb_ev[why] += 1}
}

// Write back target key: its pages are clean.
@(private)
census_flush :: proc(key: u32) {
	for p in u32(0) ..< PAGES {
		if hw.owner[p] == key {cz.dirty[p / 64] &~= 1 << (p % 64)}
	}
	// pages_mark_owner skips a state drawing into the buffers it marked last
	// (own_ok): drop that so the next draw marks the written-back pages
	// again. Marking hw.dirty and hw.owner again sets what they already hold.
	hw.own_ok = false
}

// A new state: the texture it reads and a draw over pages of another
// layout. OWN reads its own target, a texture pack's replacement no local
// memory.
@(private)
census_state :: proc(st: ^Hw_State, levels: [][2]u32, fb, z: [2]u32) {
	if st.flags & OWN_FLAG == 0 && st.flags & (1 << PACK_SHIFT) == 0 {
		for l in levels {census_wb(.Tex, l)}
	}
	census_wb(.View, fb, layout_key(st.fpsm, st.fbp, st.fbw), true)
	if z[1] != 0 {census_wb(.View, z, layout_key(st.zpsm, st.zbp, st.fbw), true)}
}

// A frame's end: its scanout, and the targets it drew into.
@(private)
census_frame :: proc(psm, fbp, fbw, dby: u32, h: int) {
	if h > 0 {census_wb(.Scan, page_span(psm, fbp, fbw, dby, dby + u32(h) - 1))}
	mib: f64
	for t in cz.tgt[:cz.ntgt] {mib += f64(t.w) * f64(t.h) * 4 * 9 / (1 << 20)}
	cz.frames += 1
	cz.tgt_sum += u64(cz.ntgt)
	cz.tgt_max = max(cz.tgt_max, u64(cz.ntgt))
	cz.mib_sum += mib
	cz.mib_max = max(cz.mib_max, mib)
	cz.ntgt = 0
}

@(private)
census_target :: proc(key, w, h: u32) {
	for &t in cz.tgt[:cz.ntgt] {
		if t.key == key {
			t.w, t.h = max(t.w, w), max(t.h, h)
			return
		}
	}
	if cz.ntgt < len(cz.tgt) {
		cz.tgt[cz.ntgt] = {key, w, h}
		cz.ntgt += 1
	}
}

@(private)
census_psm :: proc(psm: u32) -> int {
	switch psm & 0xf {
	case 0: return 0
	case 1: return 1
	case 2: return 2
	case 0xa: return 3
	}
	return 4
}

// The open pass ends: walk its primitives.
@(private)
census_pass :: proc() {
	sl := &hw.slots[hw.cur]
	n := sl.nverts - cz.v0
	if n <= 0 {return}
	resize(&cz.verts, n)
	mem.copy(raw_data(cz.verts), &([^]Hw_Vert)(sl.verts.ptr)[cz.v0], n * size_of(Hw_Vert))
	p := Census_Pass{all = CENSUS_EMPTY, sidx = max(u32)}
	p.g = {b = CENSUS_EMPTY, l = CENSUS_EMPTY}
	p.gc = p.g
	i := 0
	for _ in 0 ..< n { 	// each turn takes 3 or 6 vertices
		if i + 3 > n {break}
		k := census_prim_len(cz.verts[i:n])
		census_prim(&p, cz.verts[i:i + k], ([^]Hw_State)(sl.states.ptr))
		i += k
	}
	cz.passes += 1
	cz.bars += p.g.bars
	cz.bars_c += p.gc.bars
	cz.bar_max = max(cz.bar_max, p.g.bars)
	cz.bar_c_max = max(cz.bar_c_max, p.gc.bars)
	if p.prims >= CENSUS_DEEP {
		cz.deep += 1
		cz.deep_prims += p.prims
		cz.deep_bars += p.g.bars
		cz.deep_bars_c += p.gc.bars
	}
	if p.zfb {cz.zfb += 1}
}

// Vertices of the primitive at v[0]: 6 for a sprite, point or line (two
// triangles sharing a diagonal, hw_draw), 3 for a triangle. A fan's two
// triangles read as one, which only joins their boxes.
@(private)
census_prim_len :: proc(v: []Hw_Vert) -> int {
	if len(v) < 6 {return 3}
	xy :: proc(a, b: Hw_Vert) -> bool {return a.x == b.x && a.y == b.y}
	if xy(v[3], v[1]) && xy(v[5], v[2]) || xy(v[3], v[0]) && xy(v[4], v[2]) {return 6}
	return 3
}

// One primitive of the pass.
@(private)
census_prim :: proc(p: ^Census_Pass, v: []Hw_Vert, states: [^]Hw_State) {
	if idx := v[0].state & 0x3fff_ffff; idx != p.sidx {
		p.sidx = idx
		p.st = states[idx]
	}
	st := &p.st
	f := transmute(bit_set[Hw_Flag; u32])(st.flags & 0xffff | st.flags & (1 << u32(Hw_Flag.ZFB)))
	part := .ATE in f && st.atst >= 2
	rc := .ABE in f || .DATE in f || st.fbmsk != 0 || st.flags & OWN_FLAG != 0 || .ZFB in f || part && st.afail >= 2
	rz := .ZTE in f && st.ztst >= 2 || part && st.afail == 1
	box := census_box(v, st)
	adj := census_adj(p, v)
	p.prims += 1
	cz.prims += 1
	cz.fpsm[census_psm(st.fpsm)] += 1
	if .ZTE in f {cz.zpsm[census_psm(st.zpsm)] += 1}
	if rc || rz {
		cz.readers += 1
		if census_meet(box, p.all) {cz.meet += 1}
	}
	if rc {cz.readers_c += 1}
	census_greedy(&p.g, box, rc || rz, adj)
	census_greedy(&p.gc, box, rc, adj)
	p.all = census_union(p.all, box)
	if .ZFB in f {p.zfb = true}
	if box[3] >= box[1] {
		census_target(layout_key(st.fpsm, st.fbp, st.fbw), st.fbw * 64, u32(box[3]) + 1)
		if .ZTE in f {census_target(layout_key(st.zpsm, st.zbp, st.fbw), st.fbw * 64, u32(box[3]) + 1)}
	}
}

// The GS pixels the primitive can cover, cut to its scissor.
@(private)
census_box :: proc(v: []Hw_Vert, st: ^Hw_State) -> Census_Box {
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for &a in v {
		lo = {min(lo.x, a.x), min(lo.y, a.y)}
		hi = {max(hi.x, a.x), max(hi.y, a.y)}
	}
	b := Census_Box{i32(math.floor(lo.x)), i32(math.floor(lo.y)), i32(math.ceil(hi.x)) - 1, i32(math.ceil(hi.y)) - 1}
	return {max(b[0], i32(st.sx0)), max(b[1], i32(st.sy0)), min(b[2], i32(st.sx1)), min(b[3], i32(st.sy1))}
}

// The primitive shares an edge (two vertices) with the last one, and keeps
// its vertices as the last.
@(private)
census_adj :: proc(p: ^Census_Pass, v: []Hw_Vert) -> bool {
	shared := 0
	for &a in v {
		for q in p.prev[:p.nprev] {
			if a.x == q.x && a.y == q.y {
				shared += 1
				break
			}
		}
	}
	p.nprev = len(v)
	for &a, i in v {p.prev[i] = {a.x, a.y}}
	// A 6-vertex primitive repeats two of its vertices.
	return shared >= (len(v) == 6 ? 4 : 2)
}

@(private)
census_greedy :: proc(g: ^Census_Greedy, box: Census_Box, reader, adj: bool) {
	if reader && (census_meet(box, g.b) || !adj && census_meet(box, g.l)) {
		g.bars += 1
		g.b = CENSUS_EMPTY
	} else {
		g.b = census_union(g.b, g.l)
	}
	g.l = box
}

@(private)
census_meet :: proc(a, b: Census_Box) -> bool {
	return a[0] <= b[2] && b[0] <= a[2] && a[1] <= b[3] && b[1] <= a[3]
}

@(private)
census_union :: proc(a, b: Census_Box) -> Census_Box {
	return {min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])}
}

// The stats lines, per frame since the last, then a fresh count. The dirty
// pages carry over.
census_print :: proc() {
	if !census_on {return}
	f := f64(max(cz.frames, 1))
	fmt.eprintfln("stats: census/frame  passes %.1f  prims %.0f  readers %.0f color %.0f  meet %.0f  barriers %.1f color %.1f  max/pass %d color %d  deep (>=%d) passes %.1f prims %.0f barriers %.1f color %.1f  zfb passes %.2f",
		f64(cz.passes) / f, f64(cz.prims) / f, f64(cz.readers) / f, f64(cz.readers_c) / f, f64(cz.meet) / f,
		f64(cz.bars) / f, f64(cz.bars_c) / f, cz.bar_max, cz.bar_c_max, CENSUS_DEEP,
		f64(cz.deep) / f, f64(cz.deep_prims) / f, f64(cz.deep_bars) / f, f64(cz.deep_bars_c) / f, f64(cz.zfb) / f)
	fmt.eprint("stats: census writebacks/frame (events/targets)")
	for why in Census_Why {fmt.eprintf("  %v %.2f/%.2f", why, f64(cz.wb_ev[why]) / f, f64(cz.wb[why]) / f)}
	fmt.eprintfln("  targets %.1f max %d  MiB at s3 %.0f max %.0f", f64(cz.tgt_sum) / f, cz.tgt_max, cz.mib_sum / f, cz.mib_max)
	fmt.eprintfln("stats: census psm prims/frame  ct32 %.0f ct24 %.0f ct16 %.0f ct16s %.0f other %.0f  z32 %.0f z24 %.0f z16 %.0f z16s %.0f other %.0f",
		f64(cz.fpsm[0]) / f, f64(cz.fpsm[1]) / f, f64(cz.fpsm[2]) / f, f64(cz.fpsm[3]) / f, f64(cz.fpsm[4]) / f,
		f64(cz.zpsm[0]) / f, f64(cz.zpsm[1]) / f, f64(cz.zpsm[2]) / f, f64(cz.zpsm[3]) / f, f64(cz.zpsm[4]) / f)
	dirty, v0, verts := cz.dirty, cz.v0, cz.verts
	cz = {}
	cz.dirty, cz.v0, cz.verts = dirty, v0, verts
}
