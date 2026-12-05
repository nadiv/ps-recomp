// State files: a save state written to disk, in named sections.
//
// The part of a snapshot that names no host memory (plain regions, which
// type_plain finds pointer-free, and the snap_area memory) goes by name and
// size, so a load checks that this build registers the same state. The rest
// (regions holding pointers, the emulated heap, coroutine stacks) is only
// valid in the process that wrote it: it goes in the "local" section,
// stamped with a per-process nonce, and a load from another process refuses
// the file. Hooks with put/get add their GPU-side state ("hooks").
//
// A save or load runs from snap_serve like a snapshot (snap_op State_Save
// or State_Load, with state_path set), so it sees the same machine state at
// the same point. A refused load prints why and changes nothing.
package core

import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"

// The id a state file passes to the save and load of hooks without
// put/get: below RB_HOOK_ID, so they treat it as a save state.
STATE_HOOK_ID :: RB_HOOK_ID - 1

// Set by the host before a State_Save or State_Load: the file, and for the
// header the disc's serial, GS scale and presented frame.
state_path: string
state_serial: string
state_scale: int
state_frame: u64

@(private = "file")
STATE_FORMAT :: u32(1)

@(private = "file")
State_Header :: struct #packed {
	magic:    [4]u8,
	format:   u32,
	flat:     u8,
	scale:    u8,
	_:        [2]u8,
	frame:    u64,
	serial:   [16]u8,
	commit:   [12]u8, // informative: a load does not check it
	nonce:    u64,
	sections: u32,
}

@(private = "file")
State_Section :: struct #packed {
	name:    [16]u8,
	version: u16,
	_:       [6]u8,
	bytes:   u64,
}

// In file order; a load wants exactly these.
@(private = "file")
STATE_SECTIONS :: [4]string{"plain", "areas", "local", "hooks"}

// Names this process's local sections (0 until the first save or load).
@(private = "file")
state_nonce: u64

@(private = "file")
state_buf: [dynamic]u8

@(private = "file")
state_nonce_get :: proc() -> u64 {
	if state_nonce == 0 {state_nonce = u64(time.now()._nsec) | 1}
	return state_nonce
}

@(private = "file")
state_header :: proc() -> State_Header {
	h := State_Header {
		magic    = {'P', 'S', 'R', 'S'},
		format   = STATE_FORMAT,
		flat     = u8(FLAT),
		scale    = u8(state_scale),
		frame    = state_frame,
		nonce    = state_nonce_get(),
		sections = len(STATE_SECTIONS),
	}
	copy(h.serial[:], state_serial)
	copy(h.commit[:], COMMIT)
	return h
}

@(private = "file")
put_value :: proc(d: ^[dynamic]u8, p: ^$T) {
	append(d, ..mem.ptr_to_bytes(p))
}

// A named record: name length u16, name, size u64, bytes.
@(private = "file")
put_record :: proc(d: ^[dynamic]u8, name: string, b: []u8) {
	n, size := u16(len(name)), u64(len(b))
	put_value(d, &n)
	append(d, name)
	put_value(d, &size)
	append(d, ..b)
}

// Start a section; returns where its header is, for state_section_end.
@(private = "file")
state_section_begin :: proc(d: ^[dynamic]u8, name: string) -> int {
	s: State_Section
	copy(s.name[:], name)
	s.version = 1
	at := len(d)
	put_value(d, &s)
	return at
}

@(private = "file")
state_section_end :: proc(d: ^[dynamic]u8, at: int) {
	s := (^State_Section)(&d[at])
	s.bytes = u64(len(d) - at - size_of(State_Section))
}

// From snap_serve, with the host's allocator set.
@(private)
state_save :: proc(path: string) {
	snap_quiet()
	t := time.tick_now()
	d := &state_buf
	clear(d)
	h := state_header()
	put_value(d, &h)
	s := state_section_begin(d, "plain")
	for r, i in snap_regions {
		if snap_region_info[i].plain {put_record(d, snap_region_info[i].name, r)}
	}
	state_section_end(d, s)
	s = state_section_begin(d, "areas")
	for a, i in snap_areas {put_record(d, snap_area_names[i], a)}
	state_section_end(d, s)
	s = state_section_begin(d, "local")
	for r, i in snap_regions {
		if !snap_region_info[i].plain {append(d, ..r)}
	}
	put_heap(d)
	when !FLAT {co_stacks_put(d)}
	state_section_end(d, s)
	s = state_section_begin(d, "hooks")
	for hk in snap_hooks {
		if hk.put != nil {hk.put(d)} else {hk.save(STATE_HOOK_ID)}
	}
	state_section_end(d, s)
	if env("STATE_CENSUS") == "1" {state_census()}
	if err := os.write_entire_file(path, d[:]); err != nil {
		fmt.eprintfln("state: cannot write %s: %v", path, err)
		return
	}
	fmt.eprintfln("state: saved %s at frame %d, %d KiB in %.2f ms", path, state_frame, len(d) >> 10,
		time.duration_milliseconds(time.tick_since(t)))
}

// The regions a state file carries and the ones only this process can load.
@(private = "file")
state_census :: proc() {
	plain, local, nplain := 0, 0, 0
	for r, i in snap_regions {
		if snap_region_info[i].plain {
			plain += len(r)
			nplain += 1
		} else {
			local += len(r)
		}
	}
	areas := 0
	for a in snap_areas {areas += len(a)}
	fmt.eprintfln("state census: %d regions, %d plain (%d bytes), %d local (%d bytes); %d areas (%d bytes)",
		len(snap_regions), nplain, plain, len(snap_regions) - nplain, local, len(snap_areas), areas)
	for r, i in snap_regions {
		if !snap_region_info[i].plain {fmt.eprintfln("  local %s %d", snap_region_info[i].name, len(r))}
	}
}

// A state file's sections, located and checked against this build.
@(private = "file")
State_Parts :: struct {
	sec: [len(STATE_SECTIONS)][]u8,
}

// Why the file cannot load here, or "" when it can.
@(private = "file")
state_check :: proc(data: []u8, parts: ^State_Parts) -> string {
	if len(data) < size_of(State_Header) {return "too short"}
	h := (^State_Header)(raw_data(data))^
	want := state_header()
	switch {
	case h.magic != want.magic: return "not a state file"
	case h.format != STATE_FORMAT: return fmt.tprintf("format %d, this build reads %d", h.format, STATE_FORMAT)
	case h.flat != want.flat: return "saved by the other CPU model (FLAT or native)"
	case h.serial != want.serial: return fmt.tprintf("saved from disc %s", string(cstring(raw_data(h.serial[:]))))
	case h.sections != want.sections: return fmt.tprintf("%d sections, want %d", h.sections, want.sections)
	}
	pos := size_of(State_Header)
	for name, i in STATE_SECTIONS {
		if len(data) - pos < size_of(State_Section) {return "truncated"}
		s := (^State_Section)(&data[pos])^
		pos += size_of(State_Section)
		if string(cstring(raw_data(s.name[:]))) != name {return fmt.tprintf("section %d is not %s", i, name)}
		if u64(len(data) - pos) < s.bytes {return fmt.tprintf("section %s truncated", name)}
		parts.sec[i] = data[pos:][:s.bytes]
		pos += int(s.bytes)
	}
	if pos != len(data) {return "bytes after the last section"}
	if h.nonce != want.nonce {
		return "its local section (pointer state, heap, stacks) is from another process (PS_STATE_CENSUS=1 at save lists its regions)"
	}
	if why := state_check_records(parts.sec[0], true); why != "" {return why}
	return state_check_records(parts.sec[1], false)
}

// The records must be this build's plain regions (or areas) in order,
// with the same names and sizes.
@(private = "file")
state_check_records :: proc(sec: []u8, regions: bool) -> string {
	pos, i := 0, 0
	for pos < len(sec) {
		name, b, ok := take_record(sec, &pos)
		if !ok {return "a record runs past its section"}
		want_name, want_len, found := state_nth(regions, i)
		if !found {return fmt.tprintf("file has %s, this build does not", name)}
		if name != want_name || len(b) != want_len {
			return fmt.tprintf("record %d: file %s %d bytes, build %s %d bytes", i, name, len(b), want_name, want_len)
		}
		i += 1
	}
	if name, _, found := state_nth(regions, i); found {return fmt.tprintf("file lacks %s", name)}
	return ""
}

// The i-th plain region or area of this build.
@(private = "file")
state_nth :: proc(regions: bool, i: int) -> (name: string, size: int, found: bool) {
	if !regions {
		if i >= len(snap_areas) {return}
		return snap_area_names[i], len(snap_areas[i]), true
	}
	n := 0
	for r, j in snap_regions {
		if !snap_region_info[j].plain {continue}
		if n == i {return snap_region_info[j].name, len(r), true}
		n += 1
	}
	return
}

@(private = "file")
take_record :: proc(sec: []u8, pos: ^int) -> (name: string, b: []u8, ok: bool) {
	if len(sec) - pos^ < 2 {return}
	n := int((^u16le)(&sec[pos^])^)
	pos^ += 2
	if len(sec) - pos^ < n + 8 {return}
	name = string(sec[pos^:][:n])
	pos^ += n
	size := u64((^u64le)(&sec[pos^])^)
	pos^ += 8
	if u64(len(sec) - pos^) < size {return}
	b = sec[pos^:][:size]
	pos^ += int(size)
	return name, b, true
}

// From snap_serve, with the host's allocator set.
@(private)
state_load :: proc(path: string) {
	snap_quiet()
	t := time.tick_now()
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("state: cannot read %s: %v", path, err)
		return
	}
	defer delete(data)
	parts: State_Parts
	if why := state_check(data, &parts); why != "" {
		fmt.eprintfln("state: %s not loaded: %s", path, why)
		return
	}
	state_apply(&parts)
	fmt.eprintfln("state: loaded %s, %d KiB in %.2f ms", path, len(data) >> 10,
		time.duration_milliseconds(time.tick_since(t)))
}

// Put a checked file's state in place: records in build order (checked),
// then the local section as snap_load reads a snapshot, then the hooks.
@(private = "file")
state_apply :: proc(parts: ^State_Parts) {
	pos := 0
	for r, j in snap_regions {
		if !snap_region_info[j].plain {continue}
		_, b, _ := take_record(parts.sec[0], &pos)
		copy(r, b)
	}
	pos = 0
	for a in snap_areas {
		_, b, _ := take_record(parts.sec[1], &pos)
		copy(a, b)
	}
	local := parts.sec[2]
	pos = 0
	for r, j in snap_regions {
		if !snap_region_info[j].plain {copy(r, take(local, &pos, len(r)))}
	}
	take_heap(local, &pos)
	when !FLAT {co_stacks_take(local, &pos)}
	assert(pos == len(local), "state file: local section size mismatch")
	rb.count = 0 // as snap_load: the frames rollback holds are of the run before
	hooks := parts.sec[3]
	pos = 0
	for hk in snap_hooks {
		if hk.get != nil {hk.get(hooks, &pos)} else {hk.load(STATE_HOOK_ID)}
	}
	assert(pos == len(hooks), "state file: hooks section size mismatch")
}
