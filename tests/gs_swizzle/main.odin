// The GS swizzle as bit formulas, against the software GS's tables: the
// shaders' common.glsl computes block and column offsets with these
// formulas instead of reading tables, and this test proves each formula
// equal to its table at every index, through gs.addr32, addr16, addr8 and
// addr4 over a whole page of each format. A copy of each formula with two
// adjacent output bits swapped must differ somewhere, so the compare cannot
// pass by accident.
package main

import "core:fmt"
import "core:os"
import "ps:ps2/gs"

@(private = "file")
failed := 0

// Bit n of v, at bit m.
@(private = "file")
bit :: #force_inline proc(v, n, m: u32) -> u32 {return (v >> n & 1) << m}

// Block number in a page, from the block column x and row y.
block32 :: proc(x, y: u32) -> u32 {return bit(x, 0, 0) | bit(y, 0, 1) | bit(x, 1, 2) | bit(y, 1, 3) | bit(x, 2, 4)}
block16 :: proc(x, y: u32) -> u32 {return bit(y, 0, 0) | bit(x, 0, 1) | bit(y, 1, 2) | bit(x, 1, 3) | bit(y, 2, 4)}
block16s :: proc(x, y: u32) -> u32 {return bit(y, 0, 0) | bit(x, 0, 1) | bit(y, 2, 2) | bit(y, 1, 3) | bit(x, 1, 4)}

// Pixel offset in a block, from the pixel x and y in the block.
col32 :: proc(x, y: u32) -> u32 {return bit(x, 0, 0) | bit(y, 0, 1) | bit(x, 1, 2) | bit(x, 2, 3) | bit(y, 1, 4) | bit(y, 2, 5)}
col16 :: proc(x, y: u32) -> u32 {
	return bit(x, 3, 0) | bit(x, 0, 1) | bit(y, 0, 2) | bit(x, 1, 3) | bit(x, 2, 4) | bit(y, 1, 5) | bit(y, 2, 6)
}
col8 :: proc(x, y: u32) -> u32 {
	return bit(y, 1, 0) | bit(x, 3, 1) | bit(x, 0, 2) | bit(y, 0, 3) | bit(x, 1, 4) | ((x >> 2 ~ y >> 1 ~ y >> 2) & 1) << 5 | bit(y, 2, 6) | bit(y, 3, 7)
}
col4 :: proc(x, y: u32) -> u32 {
	return bit(y, 1, 0) | bit(x, 3, 1) | bit(x, 4, 2) | bit(x, 0, 3) | bit(y, 0, 4) | bit(x, 1, 5) | ((x >> 2 ~ y >> 1 ~ y >> 2) & 1) << 6 | bit(y, 2, 7) | bit(y, 3, 8)
}

Swz :: proc(x, y: u32) -> u32

// The formula with output bits k and k + 1 swapped; k < 0 leaves it whole.
@(private = "file")
apply :: proc(f: Swz, x, y: u32, k: int) -> u32 {
	v := f(x, y)
	if k < 0 {return v}
	a, b := v >> u32(k) & 1, v >> u32(k + 1) & 1
	return v &~ (3 << u32(k)) | a << u32(k + 1) | b << u32(k)
}

// The formulas' address of a pixel in page 0 of a buffer one page wide,
// built as gs.addr32..addr4 build theirs; `which` picks the format and
// `mut` names the formula to mutate (by `k`).
Fmt :: enum {CT32, Z32, CT16, CT16S, T8, T4}
Part :: enum {Block32, Block16, Block16s, Col32, Col16, Col8, Col4}

@(private = "file")
formula_addr :: proc(which: Fmt, x, y: u32, mut: Part, k: int) -> u32 {
	km :: proc(p, mut: Part, k: int) -> int {return p == mut ? k : -1}
	switch which {
	case .CT32, .Z32:
		b := apply(block32, x >> 3, y >> 3, km(.Block32, mut, k))
		if which == .Z32 {b ~= 24}
		return b << 6 + apply(col32, x, y, km(.Col32, mut, k))
	case .CT16:
		return apply(block16, x >> 4, y >> 3, km(.Block16, mut, k)) << 7 + apply(col16, x, y, km(.Col16, mut, k))
	case .CT16S:
		return apply(block16s, x >> 4, y >> 3, km(.Block16s, mut, k)) << 7 + apply(col16, x, y, km(.Col16, mut, k))
	case .T8:
		return apply(block32, x >> 4, y >> 4, km(.Block32, mut, k)) << 8 + apply(col8, x, y, km(.Col8, mut, k))
	case .T4:
		return apply(block16, x >> 5, y >> 4, km(.Block16, mut, k)) << 9 + apply(col4, x, y, km(.Col4, mut, k))
	}
	return 0
}

@(private = "file")
table_addr :: proc(which: Fmt, x, y: u32) -> u32 {
	switch which {
	case .CT32:
		return gs.addr32(gs.PSMCT32, 0, 1, x, y)
	case .Z32:
		return gs.addr32(gs.PSMZ32, 0, 1, x, y)
	case .CT16:
		return gs.addr16(gs.PSMCT16, 0, 1, x, y)
	case .CT16S:
		return gs.addr16(gs.PSMCT16S, 0, 1, x, y)
	case .T8:
		return gs.addr8(0, 2, x, y)
	case .T4:
		return gs.addr4(0, 2, x, y)
	}
	return 0
}

// Page width and height of each format: every block and column index once.
@(private = "file")
page := [Fmt][2]u32 {
	.CT32  = {64, 32},
	.Z32   = {64, 32},
	.CT16  = {64, 64},
	.CT16S = {64, 64},
	.T8    = {128, 64},
	.T4    = {128, 128},
}

// The formats whose address uses each formula.
@(private = "file")
users := [Part]Fmt {
	.Block32  = .CT32,
	.Block16  = .CT16,
	.Block16s = .CT16S,
	.Col32    = .CT32,
	.Col16    = .CT16,
	.Col8     = .T8,
	.Col4     = .T4,
}

// Output bits of each formula.
@(private = "file")
width := [Part]int {
	.Block32  = 5,
	.Block16  = 5,
	.Block16s = 5,
	.Col32    = 6,
	.Col16    = 7,
	.Col8     = 8,
	.Col4     = 9,
}

// Pixels of the page where the formulas and the tables disagree.
@(private = "file")
mismatches :: proc(which: Fmt, mut: Part, k: int) -> int {
	n := 0
	for y in 0 ..< page[which].y {
		for x in 0 ..< page[which].x {
			if formula_addr(which, x, y, mut, k) != table_addr(which, x, y) {n += 1}
		}
	}
	return n
}

main :: proc() {
	pixels := 0
	for which in Fmt {
		n := mismatches(which, .Block32, -1)
		pixels += int(page[which].x * page[which].y)
		if n != 0 {
			fmt.eprintfln("%v: %d pixels where the formulas and the tables disagree", which, n)
			failed += 1
		}
	}
	mutants := 0
	for p in Part {
		for k in 0 ..< width[p] - 1 {
			mutants += 1
			if mismatches(users[p], p, k) == 0 {
				fmt.eprintfln("%v with bits %d and %d swapped still matches %v's table", p, k, k + 1, users[p])
				failed += 1
			}
		}
	}
	fmt.printfln("%d pixels compared, %d mutants caught", pixels, mutants - failed)
	if failed > 0 {
		fmt.eprintfln("gs_swizzle: %d failed", failed)
		os.exit(1)
	}
	fmt.println("gs_swizzle: ok")
}
