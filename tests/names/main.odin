// recomp --names' pieces: mips.ratio, matching_blocks and opcodes against
// values Python's difflib.SequenceMatcher(None, a, b, autojunk=False) gave
// (the thresholds in r5900/names_tiers.odin were measured with difflib),
// r5900.name_body's masking, mips.canonical, mips.sdk_versions.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "ps:recomp/mips"
import "ps:recomp/r5900"

@(private = "file")
failed: int

@(private = "file")
check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		fmt.eprintfln("FAIL names: %s (line %d)", what, loc.line)
		failed += 1
	}
}

@(private = "file")
Case :: struct {
	a, b:   []u32,
	ratio:  f64,
	blocks: []mips.Block,
	ops:    []mips.Opcode,
}

@(private = "file")
test_difflib :: proc() {
	E, R, D, I :: mips.Op_Tag.Equal, mips.Op_Tag.Replace, mips.Op_Tag.Delete, mips.Op_Tag.Insert
	cases := []Case {
		{{1, 2, 3, 4, 5}, {1, 2, 9, 4, 5}, 0.8, {{0, 0, 2}, {3, 3, 2}, {5, 5, 0}}, {{E, 0, 2, 0, 2}, {R, 2, 3, 2, 3}, {E, 3, 5, 3, 5}}},
		{
			{1, 2, 3, 1, 2, 3, 7},
			{3, 1, 2, 7, 1, 2},
			0.6153846153846154,
			{{2, 0, 3}, {6, 3, 1}, {7, 6, 0}},
			{{D, 0, 2, 0, 0}, {E, 2, 5, 0, 3}, {D, 5, 6, 3, 3}, {E, 6, 7, 3, 4}, {I, 7, 7, 4, 6}},
		},
		{{5, 5, 5, 5}, {5, 5}, 0.6666666666666666, {{0, 0, 2}, {4, 2, 0}}, {{E, 0, 2, 0, 2}, {D, 2, 4, 2, 2}}},
		{{1, 2, 3}, {4, 5, 6}, 0, {{3, 3, 0}}, {{R, 0, 3, 0, 3}}},
		{{}, {1}, 0, {{0, 1, 0}}, {{I, 0, 0, 0, 1}}},
		{
			{7, 8, 7, 8, 9, 1, 2, 3, 4, 7, 8},
			{9, 7, 8, 1, 2, 3, 4, 4, 7},
			0.7,
			{{0, 1, 2}, {5, 3, 4}, {9, 8, 1}, {11, 9, 0}},
			{{I, 0, 0, 0, 1}, {E, 0, 2, 1, 3}, {D, 2, 5, 3, 3}, {E, 5, 9, 3, 7}, {I, 9, 9, 7, 8}, {E, 9, 10, 8, 9}, {D, 10, 11, 9, 9}},
		},
	}
	for c, i in cases {
		r := mips.ratio(c.a, c.b)
		check(math.abs(r - c.ratio) < 1e-12, fmt.tprintf("case %d ratio %v, difflib %v", i, r, c.ratio))
		check(mips.quick_ratio(c.a, c.b) >= r && mips.real_quick_ratio(c.a, c.b) >= mips.quick_ratio(c.a, c.b), fmt.tprintf("case %d bounds", i))
		check(slice.equal(mips.matching_blocks(c.a, c.b), c.blocks), fmt.tprintf("case %d blocks %v", i, mips.matching_blocks(c.a, c.b)))
		check(slice.equal(mips.opcodes(c.a, c.b), c.ops), fmt.tprintf("case %d opcodes %v", i, mips.opcodes(c.a, c.b)))
	}
	free_all(context.temp_allocator)
}

// Relocated fields masked: a jal's target (and the call kept), a lui's
// immediate, an addiu and a load on the lui's register, a $gp load; an
// addiu on another register kept whole.
@(private = "file")
test_mask :: proc() {
	words := []u32 {
		0x0C0FFB0C, // jal 0x3fec30
		0x3C04007C, // lui $a0, 0x7c
		0x24848800, // addiu $a0, $a0, -0x7800
		0x8C850010, // lw $a1, 0x10($a0)
		0x8F828010, // lw $v0, -0x7ff0($gp)
		0x24060040, // addiu $a2, $zero, 0x40
		0x03E00008, // jr $ra
		0x00000000,
	}
	b := r5900.name_body(0x100000, words)
	want := []u32{0x0C000000, 0x3C040000, 0x24840000, 0x8C850000, 0x8F820000, 0x24060040, 0x03E00008, 0}
	check(slice.equal(b.masked, want), fmt.tprintf("masked %x", b.masked))
	check(slice.equal(b.calls, []u32{0x3fec30}), fmt.tprintf("calls %x", b.calls))
}

@(private = "file")
test_strings :: proc() {
	check(mips.canonical("ps2__sceCd_cd_callback") == "sceCd_cd_callback", "canonical ps2_ and _")
	check(mips.canonical("__main") == "main", "canonical __")
	raw := transmute([]u8)string("\x00PsIIlibkernl2710\x00xPsIIlibgraph2700\x00PsIIlibkernl2710\x00PsIIbogus\x00PsIIlibpad 2200\x00")
	v := mips.sdk_versions(raw)
	check(slice.equal(v, []string{"libgraph 2700", "libkernl 2710", "libpad 2200"}), fmt.tprintf("sdk %v", v))
}

main :: proc() {
	test_difflib()
	test_mask()
	test_strings()
	if failed != 0 {
		os.exit(1)
	}
	fmt.println("ok names")
}
