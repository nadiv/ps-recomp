// State file test for a FLAT build (-define:PS_FLAT=true). With every
// region encoded the file carries no heap: its load frees the heap blocks
// this process's regions reach and decodes the file's objects anew. Owned
// pointers in a dynamic array, and in a region registered whole as owned
// (snap_add_own), load as one new object where they shared one. A block a
// "keep" word points into stays allocated, though the walk reaches it: the
// load leaves the keep word as it is.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "ps:core"
import "ps:tests/capture"

Obj :: struct {
	n:    int,
	name: string,
}

Coded :: struct {
	objs: [dynamic]^Obj `snap:"own"`, // a, a again, then b
	vals: []u32,
	held: rawptr `snap:"keep"`, // vals' data at the save
}
coded: Coded
// snap_add_own: a, then nil.
table: [dynamic]^Obj

PATH :: "state_flat_test.bin"

main :: proc() {
	when !core.FLAT {
		fmt.eprintln("tests/state_flat is for a FLAT build: -define:PS_FLAT=true")
		os.exit(2)
	}
	if len(os.args) > 1 {
		xlate_child(os.args[1])
		return
	}
	core.snap_init(1 << 20)
	core.snap_add(&coded)
	core.snap_add_own(&table)
	context.allocator = core.emu_allocator()
	a := new(Obj)
	a^ = {1, "a"}
	b := new(Obj)
	b^ = {2, "b"}
	append(&coded.objs, a, a, b)
	append(&table, a, nil)
	coded.vals = make([]u32, 3)
	coded.vals[0], coded.vals[1], coded.vals[2] = 7, 8, 9
	coded.held = raw_data(coded.vals)
	held := coded.held

	core.snap_op, core.state_path = .State_Save, PATH
	core.snap_yield()
	defer os.remove(PATH)
	core.snap_op, core.state_path = .State_Load, PATH
	core.snap_yield()
	// Fill the emulated heap with blocks of vals' size until it runs out
	// (the buddy allocator's own procedure: the emulated heap's makes a full
	// heap fatal): one would take vals' old block had the load freed it.
	over := false
	for {
		b, err := mem.buddy_allocator_proc(context.allocator.data, .Alloc, 3 * size_of(u32), align_of(u32), nil, 0)
		if err != nil {break}
		x := ([^]u32)(raw_data(b))[:3]
		for &v in x {v = 0xdead}
		over ||= raw_data(x) == held
	}

	c := &coded
	ok := len(c.objs) == 3 && c.objs[0] != nil && c.objs[0] == c.objs[1] && c.objs[0].n == 1 && c.objs[0].name == "a"
	ok &&= c.objs[2] != nil && c.objs[2] != c.objs[0] && c.objs[2].n == 2 && c.objs[2].name == "b"
	ok &&= len(table) == 2 && table[0] == c.objs[0] && table[1] == nil
	if !ok {
		fmt.eprintln("FAIL owned objects after the load:", c.objs, table)
		os.exit(1)
	}
	fmt.println("ok owned pointers in a dynamic array and an owned region")
	kv := ([^]u32)(held)
	if len(c.vals) != 3 || c.vals[0] != 7 || c.vals[2] != 9 || raw_data(c.vals) == held || c.held != held || kv[0] != 7 || kv[1] != 8 || kv[2] != 9 || over {
		fmt.eprintln("FAIL the keep word's block after the load:", c.vals, raw_data(c.vals), held, c.held, kv[:3], over)
		os.exit(1)
	}
	fmt.println("ok a block a keep word points into stays allocated")
	test_xlate()
}

// Across builds: one binary stands for three, each a child process that
// registers its own version of the same regions (snap_add names them by the
// expression given). "save" writes a file with version 1 of each; "load"
// reads it with a field added, one dropped and one moved in lay_a (encoded,
// and in its dynamic array's elements) and lay_c (plain), and lay_e.v
// retyped through a converter; "retyped" also
// has lay_b.x grown from u32 to u64, which refuses the file.
Item_1 :: struct {
	a:    u32,
	gone: u16,
}
Item_2 :: struct {
	extra: u8,
	a:     u32,
}
Lay_A_1 :: struct {
	name:    string,
	n:       u32,
	dropped: u32,
	items:   [dynamic]Item_1,
}
Lay_A_2 :: struct {
	added: u64,
	items: [dynamic]Item_2,
	n:     u32,
	name:  string,
}
Lay_B_1 :: struct {
	x, y: u32,
}
Lay_B_2 :: struct {
	x: u64,
	y: u32,
}
Lay_C_1 :: struct {
	p: u32,
	q: u16,
}
Lay_C_2 :: struct {
	q: u16,
	r: u8,
	p: u32,
}
// An owned region of owned objects, each with owned objects of its own.
Ent :: struct {
	obj: ^Obj `snap:"own"`,
	off: u32,
}
Lay_D_1 :: struct {
	ee:   u32,
	name: string,
	subs: []Ent,
	n:    int,
}
Lay_D_2 :: struct {
	ee:    u32,
	probe: u32,
	name:  string,
	subs:  []Ent,
	n:     int,
}
// lay_e.v: an array in version 1, its elements swapped into a struct in
// version 2, which loads through core.state_convert.
Lay_E_1 :: struct {
	k: u32,
	v: [2]u32,
}
Swapped :: struct {
	b, a: u32,
}
Lay_E_2 :: struct {
	k: u32,
	v: Swapped,
}
a1: Lay_A_1
a2: Lay_A_2
e1: Lay_E_1
e2: Lay_E_2
d1: [dynamic]^Lay_D_1
d2: [dynamic]^Lay_D_2
b1: Lay_B_1
b2: Lay_B_2
c1: Lay_C_1
c2: Lay_C_2

XPATH :: "state_flat_xlate.bin"

xlate_child :: proc(stage: string) {
	core.snap_init(1 << 20)
	switch stage {
	case "save":
		core.snap_add(&a1, "&lay_a")
		core.snap_add(&b1, "&lay_b")
		core.snap_add(&c1, "&lay_c")
		core.snap_add_own(&d1, "&lay_d")
		core.snap_add(&e1, "&lay_e")
		e1 = {8, {1, 2}}
		context.allocator = core.emu_allocator()
		a1 = {"held", 5, 9, nil}
		append(&a1.items, Item_1{1, 7}, Item_1{2, 8})
		o := new(Obj)
		o^ = {6, "o"}
		e := new(Lay_D_1)
		e^ = {3, "d", make([]Ent, 2), 4}
		e.subs[0], e.subs[1] = {o, 1}, {o, 2}
		append(&d1, e, e, nil)
		b1 = {3, 4}
		c1 = {11, 12}
		core.snap_op, core.state_path = .State_Save, XPATH
		core.snap_yield()
		os.exit(0)
	case "load":
		core.snap_add(&a2, "&lay_a")
		core.snap_add(&b1, "&lay_b")
		core.snap_add(&c2, "&lay_c")
		core.snap_add_own(&d2, "&lay_d")
		core.snap_add(&e2, "&lay_e")
		core.state_convert(Swapped, [2]u32, proc(dst: ^Swapped, src: ^[2]u32) {dst^ = {b = src[1], a = src[0]}})
		a2.added = 77
		c2.r = 9
		core.snap_op, core.state_path = .State_Load, XPATH
		core.snap_yield()
		ok := a2.added == 0 && a2.n == 5 && a2.name == "held" && len(a2.items) == 2
		ok = ok && a2.items[0] == {0, 1} && a2.items[1] == {0, 2}
		ok &&= b1 == {3, 4} && c2 == {12, 0, 11} && e2 == {8, {b = 2, a = 1}}
		ok = ok && len(d2) == 3 && d2[0] != nil && d2[0] == d2[1] && d2[2] == nil
		ok = ok && d2[0].ee == 3 && d2[0].probe == 0 && d2[0].name == "d" && d2[0].n == 4 && len(d2[0].subs) == 2
		ok = ok && d2[0].subs[0].obj != nil && d2[0].subs[0].obj == d2[0].subs[1].obj && d2[0].subs[0].obj^ == {6, "o"}
		ok = ok && d2[0].subs[0].off == 1 && d2[0].subs[1].off == 2
		if !ok {
			fmt.eprintln("FAIL load across a layout change:", a2, b1, c2, d2, e2)
			os.exit(1)
		}
		os.exit(0)
	case "retyped":
		core.snap_add(&a2, "&lay_a")
		core.snap_add(&b2, "&lay_b")
		core.snap_add(&c2, "&lay_c")
		core.snap_add_own(&d2, "&lay_d")
		core.snap_add(&e1, "&lay_e")
		a2.added, b2, c2 = 77, {1, 2}, {5, 6, 7}
		core.snap_op, core.state_path = .State_Load, XPATH
		core.snap_yield()
		if a2.added != 77 || a2.name != "" || b2 != {1, 2} || c2 != {5, 6, 7} {
			fmt.eprintln("FAIL a refused load changed state:", a2, b2, c2)
			os.exit(1)
		}
		os.exit(0)
	}
	fmt.eprintln("tests/state_flat: no stage", stage)
	os.exit(2)
}

// Run stage as a child; its stderr, or exit on a failure to run or pass.
xlate_run :: proc(stage: string) -> string {
	self, err := os.get_executable_path(context.temp_allocator)
	state: os.Process_State
	out, errs: []u8
	if err == nil {
		state, out, errs, err = capture.exec({command = {self, stage}}, context.temp_allocator)
	}
	if err != nil || !state.exited || state.exit_code != 0 {
		fmt.eprintfln("FAIL across builds, %s: %v, exited %v, status %d, stdout %q, stderr:\n%s", stage, err, state.exited, state.exit_code, out, errs)
		os.exit(1)
	}
	return string(errs)
}

test_xlate :: proc() {
	_ = xlate_run("save")
	defer os.remove(XPATH)
	errs := xlate_run("load")
	want := [?]string {
		"state: state_flat/main.odin:&lay_a.dropped: dropped",
		"state: state_flat/main.odin:&lay_a.added: added",
		"state: state_flat/main.odin:&lay_a.items[].gone: dropped",
		"state: state_flat/main.odin:&lay_a.items[].extra: added",
		"state: state_flat/main.odin:&lay_c.r: added",
		"state: state_flat/main.odin:&lay_d[].probe: added",
		"state: loaded",
	}
	for w in want {
		if !strings.contains(errs, w) {
			fmt.eprintfln("FAIL across builds: no %q in:\n%s", w, errs)
			os.exit(1)
		}
	}
	fmt.println("ok a field added loads zeroed, one dropped is ignored, both listed")
	fmt.println("ok a field retyped with a state_convert loads through it")
	errs = xlate_run("retyped")
	if !strings.contains(errs, "not loaded: state_flat/main.odin:&lay_b.x: its type changed") || strings.contains(errs, ": added") {
		fmt.eprintfln("FAIL across builds: lay_b.x retyped did not refuse, naming it:\n%s", errs)
		os.exit(1)
	}
	fmt.println("ok a field retyped refuses the load, naming it")
}
