// EE MMI halfword multiplies (ps2/cpu alu.odin) against a lane-by-lane
// model, run on every target in CI. cpu.pmulth, cpu.pmaddh and cpu.pmsubh
// work on whole vectors; the model is the scalar loop they replaced, one
// product and one LO or HI word at a time. Every pair of edge halfwords, then
// random registers, with LO and HI at wrapping extremes, through rd = 0, rd
// as rs or rt, and rs = rt.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import cpu "ps:ps2/cpu"

Op :: enum u8 {Mult, Madd, Msub}

// The product of halfword k goes to LO (k & 2 clear) or HI, word
// (k & 1) | ((k >> 1) & 2); rd gets LO and HI's even words.
model :: proc(c: ^cpu.Cpu, op: Op, rd, rs, rt: u8) {
	s, t := cpu.reg(&c.r, rs)^, cpu.reg(&c.r, rt)^
	for k in 0 ..< 8 {
		p := i32(s.sh[k]) * i32(t.sh[k])
		dst := (k & 2) != 0 ? &c.hi : &c.lo
		lane := (k & 1) | ((k >> 1) & 2)
		switch op {
		case .Madd: dst.sw[lane] += p
		case .Msub: dst.sw[lane] -= p
		case .Mult: dst.sw[lane] = p
		}
	}
	if rd != 0 {cpu.reg(&c.r, rd).w = {c.lo.w[0], c.hi.w[0], c.lo.w[2], c.hi.w[2]}}
}

EDGE := [?]i16{0, 1, -1, 2, -2, 0x7fff, -0x8000, -0x7fff, 0x4000, -0x4000, 0x00ff, 0x1234, -0x5678}
ACC := [?]u32{0, 1, 0xffffffff, 0x7fffffff, 0x80000000, 0x7fff0000, 0x8000ffff, 0x12345678}

// rd, rs, rt: distinct, rd = 0, rd = rs, rd = rt, rs = rt.
REGS := [?][3]u8{{3, 1, 2}, {0, 1, 2}, {1, 1, 2}, {2, 1, 2}, {3, 1, 1}, {1, 1, 1}}

checks, failed: int

run :: proc(op: Op, regs: [3]u8) {
	want := cpu.state
	model(&want, op, regs[0], regs[1], regs[2])
	switch op {
	case .Mult: cpu.pmulth(regs[0], regs[1], regs[2])
	case .Madd: cpu.pmaddh(regs[0], regs[1], regs[2])
	case .Msub: cpu.pmsubh(regs[0], regs[1], regs[2])
	}
	checks += 1
	same := cpu.state.lo.q == want.lo.q && cpu.state.hi.q == want.hi.q
	for g, n in cpu.state.r.slot {same &&= g.q == want.r.slot[n].q}
	if !same {
		failed += 1
		if failed <= 10 {
			fmt.eprintfln("FAIL %v rd %d rs %d rt %d:\n  lo %32x hi %32x\n  want lo %32x hi %32x\n  rd %32x want %32x",
				op, regs[0], regs[1], regs[2], cpu.state.lo.q, cpu.state.hi.q, want.lo.q, want.hi.q,
				cpu.reg(&cpu.state.r, regs[0]).q, cpu.reg(&want.r, regs[0]).q)
		}
	}
	cpu.state = want // the next case starts from the model's state either way
}

set_acc :: proc(a: u32) {
	for k in 0 ..< 4 {
		cpu.state.lo.w[k] = a ~ u32(k) * 0x01010101
		cpu.state.hi.w[k] = ~a + u32(k)
	}
}

main :: proc() {
	rand.reset(51)
	// Every pair of edge halfwords, in every lane at once (rs lanes rotate
	// through EDGE so each lane meets each pair).
	for a, i in EDGE {
		for b in EDGE {
			for acc in ACC {
				for regs in REGS {
					for op in Op {
						cpu.state = {}
						for k in 0 ..< 8 {
							cpu.reg(&cpu.state.r, 1).sh[k] = EDGE[(i + k) % len(EDGE)]
							cpu.reg(&cpu.state.r, 2).sh[k] = k == 0 ? b : (k & 1 == 0 ? a : b)
						}
						cpu.reg(&cpu.state.r, 1).sh[3] = a
						cpu.reg(&cpu.state.r, 3).q = 0xdeadbeef_01234567_89abcdef_55aa55aa
						set_acc(acc)
						run(op, regs)
					}
				}
			}
		}
	}
	// Random registers and accumulators, chained (LO and HI carry over).
	cpu.state = {}
	for _ in 0 ..< 200000 {
		for n in 1 ..= 3 {
			cpu.reg(&cpu.state.r, n).d = {rand.uint64(), rand.uint64()}
		}
		if rand.uint32() & 7 == 0 {set_acc(rand.uint32())}
		run(Op(rand.uint32() % 3), REGS[rand.uint32() % len(REGS)])
	}
	// PMFHL.LH: LO and HI's low halfwords, by the model's lane order.
	for _ in 0 ..< 10000 {
		cpu.state.lo.d = {rand.uint64(), rand.uint64()}
		cpu.state.hi.d = {rand.uint64(), rand.uint64()}
		lo, hi := cpu.state.lo, cpu.state.hi
		want := [8]u16{lo.h[0], lo.h[2], hi.h[0], hi.h[2], lo.h[4], lo.h[6], hi.h[4], hi.h[6]}
		cpu.pmfhl(3, 3)
		checks += 1
		if cpu.reg(&cpu.state.r, 3).h != want {
			failed += 1
			if failed <= 10 {fmt.eprintfln("FAIL pmfhl.lh: %v want %v", cpu.reg(&cpu.state.r, 3).h, want)}
		}
	}
	fmt.printfln("ee_mmi: %d checks, %d failed", checks, failed)
	if failed != 0 {os.exit(1)}
}
