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
import "ps:core"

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
}
