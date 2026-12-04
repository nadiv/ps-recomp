// One discovered function as GNU as text, the form the m2c decompiler reads
// (recomp --asm). Both consoles print through the R5900 decoder: a MIPS I
// word decodes the same, and asm_other names the R3000-only forms. Any other
// word prints as `.word`, never as a guessed instruction.
package r5900

import "core:fmt"
import "core:strings"
import "../mips"

@(rodata)
GPR_NAMES := [32]string {
	"zero", "at", "v0", "v1", "a0", "a1", "a2", "a3",
	"t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7",
	"s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7",
	"t8", "t9", "k0", "k1", "gp", "sp", "fp", "ra",
}

// The text of f, a function of img: `glabel` at its entry, `.L<addr>:` at
// each label, its reached instructions in address order (a delay slot right
// after its branch), and each jump table it reads as `.word .L<addr>` lines
// under `glabel jtbl_<addr>` in .rodata. The `lui` and the `addiu` or `lw`
// that build a table's address name it by %hi and %lo, as m2c finds a switch.
// names gives a name by address for calls and jumps out of f, func_<addr>
// otherwise. ee is false for an R3000 (PS1) program: its cop2 moves print
// without the EE's interlock suffix.
asm_function :: proc(b: ^strings.Builder, img: mips.Image, f: ^mips.Func, names: map[u32]string, ee: bool) {
	pcs := mips.sorted_pcs(f)
	defer delete(pcs)
	// Jump tables: their cases, and the symbol each building instruction names.
	tables: map[u32][dynamic]u32
	hi_sym, lo_sym: map[u32]u32
	defer {
		for _, c in tables {delete(c)}
		delete(tables)
		delete(hi_sym)
		delete(lo_sym)
	}
	labels: mips.Set
	defer delete(labels)
	for pc in pcs {
		i := decode(pc, f.insns[pc].w)
		if has_delay(i) && i.kind != .Jr && i.kind != .Jalr && i.target in f.insns {
			labels[i.target] = {}
		}
		if i.op != .JR || i.rs == 0 || i.rs == 31 {continue}
		tb, ok := mips.table_build(img, f.start, pc, u32(i.rs))
		if !ok || tb.table & 3 != 0 || tb.table in tables {continue}
		cases: [dynamic]u32
		for n in u32(0) ..< mips.MAX_CASES {
			v, v_ok := mips.word(img, tb.table + 4 * n)
			if !v_ok || v not_in f.insns {break}
			append(&cases, v)
			labels[v] = {}
		}
		if len(cases) == 0 {
			delete(cases)
			continue
		}
		tables[tb.table] = cases
		// The low half sits in the addiu, or in the lw without one; an
		// addiu and an lw offset both is no one symbol's %lo.
		lw_off := mips.sx16(mips.word(img, tb.lw) or_else 0)
		lo := tb.addiu != 0 ? tb.addiu : tb.lw
		if tb.addiu != 0 && lw_off != 0 || tb.lui in hi_sym || lo in lo_sym {continue}
		hi_sym[tb.lui] = tb.table
		lo_sym[lo] = tb.table
	}
	for a in f.labels {
		if a in f.insns {labels[a] = {}}
	}
	name := func_name(names, f.entry)
	mips.line(b, "# %s\n.set noat\n.set noreorder\n\n.section .text\n", ee ? "r5900" : "r3000")
	mips.line(b, "glabel %s", name)
	prev := u32(0)
	for pc, k in pcs {
		if k > 0 && pc != prev + 4 {
			mips.line(b, "    # %d words not reached", (pc - prev - 4) / 4)
		}
		prev = pc
		if pc != f.entry && pc in labels {
			mips.line(b, ".L%08X:", pc)
		}
		i := decode(pc, f.insns[pc].w)
		strings.write_string(b, pc in f.delay ? "     " : "    ")
		asm_insn(b, i, f, labels, names, ee, hi_sym[pc] or_else 0, lo_sym[pc] or_else 0)
		mips.line(b, "  # %08X %08X", pc, i.w)
	}
	if len(tables) == 0 {return}
	mips.line(b, "\n.section .rodata")
	starts: mips.Set
	defer delete(starts)
	for t in tables {starts[t] = {}}
	order := mips.sorted_keys(starts)
	defer delete(order)
	for t in order {
		mips.line(b, "\nglabel jtbl_%08X", t)
		for v in tables[t] {
			mips.line(b, "    .word .L%08X", v)
		}
	}
}

// A function walked from entry, a symbol discovery found no function at,
// up to end (where the function holding it ends).
asm_walk :: proc(img: mips.Image, entry, end: u32) -> ^mips.Func {
	f := mips.func_make(entry, end)
	mips.discover(RULES, img, f, nil)
	return f
}

// The name of the function at a: names' own, or func_<a>.
func_name :: proc(names: map[u32]string, a: u32) -> string {
	if n, ok := names[a]; ok {return n}
	return fmt.tprintf("func_%08X", a)
}

// One instruction, without its newline. hi and lo, when not 0, are the jump
// table a `lui` builds the high half of, or an `addiu`/`lw` the low half.
@(private = "file")
asm_insn :: proc(b: ^strings.Builder, i: Insn, f: ^mips.Func, labels: mips.Set, names: map[u32]string, ee: bool, hi, lo: u32) {
	r :: proc(n: u8) -> string {return GPR_NAMES[n]}
	simm :: proc(v: u16) -> string {
		s := i32(i16(v))
		return s < 0 ? fmt.tprintf("-0x%X", -s) : fmt.tprintf("0x%X", s)
	}
	target := ""
	if has_delay(i) && i.kind != .Jr && i.kind != .Jalr {
		target = i.target in labels ? fmt.tprintf(".L%08X", i.target) : func_name(names, i.target)
		if i.target == f.entry {target = func_name(names, f.entry)}
	}
	mn := strings.to_lower(fmt.tprint(i.op), context.temp_allocator)
	mn, _ = strings.replace_all(mn, "_", ".", context.temp_allocator)
	mem := lo != 0 && i.op == .LW ? fmt.tprintf("%%lo(jtbl_%08X)($%s)", lo, r(i.rs)) : fmt.tprintf("%s($%s)", simm(i.imm), r(i.rs))
	out :: proc(b: ^strings.Builder, format: string, args: ..any) {fmt.sbprintf(b, format, ..args)}
	#partial switch i.op {
	case .INVALID:
		asm_other(b, i)
	case .SLL, .SRL, .SRA, .DSLL, .DSRL, .DSRA, .DSLL32, .DSRL32, .DSRA32, .PSLLH, .PSRLH, .PSRAH, .PSLLW, .PSRLW, .PSRAW:
		if i.w == 0 {
			out(b, "nop")
		} else {
			out(b, "%-11s $%s, $%s, %d", mn, r(i.rd), r(i.rt), i.sa)
		}
	case .SLLV, .SRLV, .SRAV, .DSLLV, .DSRLV, .DSRAV, .PSLLVW, .PSRLVW, .PSRAVW:
		out(b, "%-11s $%s, $%s, $%s", mn, r(i.rd), r(i.rt), r(i.rs))
	case .JR:
		out(b, "%-11s $%s", mn, r(i.rs))
	case .JALR:
		if i.rd == 31 {
			out(b, "%-11s $%s", mn, r(i.rs))
		} else {
			out(b, "%-11s $%s, $%s", mn, r(i.rd), r(i.rs))
		}
	case .SYSCALL:
		code := i.w >> 6 & 0xfffff
		if code == 0 {out(b, "syscall")} else {out(b, "%-11s 0x%X", mn, code)}
	case .BREAK:
		hi_code, lo_code := i.w >> 16 & 0x3ff, i.w >> 6 & 0x3ff
		switch {
		case lo_code != 0: out(b, "%-11s %d, %d", mn, hi_code, lo_code)
		case hi_code != 0: out(b, "%-11s %d", mn, hi_code)
		case:              out(b, "break")
		}
	case .SYNC:
		out(b, i.sa & 0x10 != 0 ? "sync.p" : "sync")
	case .MFHI, .MFLO, .MFSA, .MFHI1, .MFLO1, .PMFHI, .PMFLO:
		out(b, "%-11s $%s", mn, r(i.rd))
	case .MTHI, .MTLO, .MTSA, .MTHI1, .MTLO1, .PMTHI, .PMTLO:
		out(b, "%-11s $%s", mn, r(i.rs))
	case .MULT, .MULTU, .MULT1, .MULTU1, .MADD, .MADDU, .MADD1, .MADDU1:
		if i.rd == 0 {
			out(b, "%-11s $%s, $%s", mn, r(i.rs), r(i.rt))
		} else {
			out(b, "%-11s $%s, $%s, $%s", mn, r(i.rd), r(i.rs), r(i.rt))
		}
	case .DIV, .DIVU, .DIV1, .DIVU1:
		out(b, "%-11s $zero, $%s, $%s", mn, r(i.rs), r(i.rt))
	case .TGE, .TGEU, .TLT, .TLTU, .TEQ, .TNE, .PDIVW, .PDIVUW, .PDIVBW:
		out(b, "%-11s $%s, $%s", mn, r(i.rs), r(i.rt))
	case .TRAPI:
		T := [8]string{"tgei", "tgeiu", "tlti", "tltiu", "teqi", "", "tnei", ""}
		out(b, "%-11s $%s, %s", T[i.rt & 7], r(i.rs), simm(i.imm))
	case .MTSAB, .MTSAH:
		out(b, "%-11s $%s, 0x%X", mn, r(i.rs), i.imm)
	case .BLTZ, .BGEZ, .BLTZL, .BGEZL, .BLTZAL, .BGEZAL, .BLTZALL, .BGEZALL, .BLEZ, .BGTZ, .BLEZL, .BGTZL:
		out(b, "%-11s $%s, %s", mn, r(i.rs), target)
	case .BEQ, .BNE, .BEQL, .BNEL:
		out(b, "%-11s $%s, $%s, %s", mn, r(i.rs), r(i.rt), target)
	case .J, .JAL, .BC0F, .BC0T, .BC0FL, .BC0TL, .BC1F, .BC1T, .BC1FL, .BC1TL, .BC2F, .BC2T, .BC2FL, .BC2TL:
		out(b, "%-11s %s", mn, target)
	case .ADDI, .ADDIU, .SLTI, .SLTIU, .DADDI, .DADDIU:
		if lo != 0 {
			out(b, "%-11s $%s, $%s, %%lo(jtbl_%08X)", mn, r(i.rt), r(i.rs), lo)
		} else {
			out(b, "%-11s $%s, $%s, %s", mn, r(i.rt), r(i.rs), simm(i.imm))
		}
	case .ANDI, .ORI, .XORI:
		out(b, "%-11s $%s, $%s, 0x%X", mn, r(i.rt), r(i.rs), i.imm)
	case .LUI:
		if hi != 0 {
			out(b, "%-11s $%s, %%hi(jtbl_%08X)", mn, r(i.rt), hi)
		} else {
			out(b, "%-11s $%s, 0x%X", mn, r(i.rt), i.imm)
		}
	case .LB, .LH, .LW, .LBU, .LHU, .LWU, .LWL, .LWR, .LD, .LDL, .LDR, .LQ, .SB, .SH, .SW, .SWL, .SWR, .SD, .SDL, .SDR, .SQ:
		out(b, "%-11s $%s, %s", mn, r(i.rt), mem)
	case .LWC1, .SWC1:
		out(b, "%-11s $f%d, %s", mn, i.rt, mem)
	case .LQC2, .SQC2:
		out(b, "%-11s $vf%d, %s", mn, i.rt, mem)
	case .CACHE:
		out(b, "%-11s 0x%X, %s", mn, i.rt, mem)
	case .PREF:
		out(b, "%-11s %d, %s", mn, i.rt, mem)
	case .MFC0, .MTC0:
		out(b, "%-11s $%s, $%d", mn, r(i.rt), i.rd)
	case .TLBR, .TLBWI, .TLBWR, .TLBP, .ERET, .EI, .DI:
		out(b, mn)
	case .MFC1, .MTC1:
		out(b, "%-11s $%s, $f%d", mn, r(i.rt), i.rd)
	case .CFC1, .CTC1:
		out(b, "%-11s $%s, $%d", mn, r(i.rt), i.rd)
	case .ADD_S, .SUB_S, .MUL_S, .DIV_S, .MADD_S, .MSUB_S, .MAX_S, .MIN_S, .RSQRT_S:
		out(b, "%-11s $f%d, $f%d, $f%d", mn, i.sa, i.rd, i.rt)
	case .SQRT_S:
		out(b, "%-11s $f%d, $f%d", mn, i.sa, i.rt)
	case .ABS_S, .MOV_S, .NEG_S, .CVT_W_S, .CVT_S_W:
		out(b, "%-11s $f%d, $f%d", mn, i.sa, i.rd)
	case .ADDA_S, .SUBA_S, .MULA_S, .MADDA_S, .MSUBA_S, .C_F_S, .C_EQ_S, .C_LT_S, .C_LE_S:
		out(b, "%-11s $f%d, $f%d", mn, i.rd, i.rt)
	case .QMFC2, .QMTC2:
		out(b, "%-11s $%s, $vf%d", fmt.tprintf("%s%s", mn, i.w & 1 != 0 ? ".i" : ".ni"), r(i.rt), i.rd)
	case .CFC2, .CTC2:
		if ee {
			out(b, "%-11s $%s, $vi%d", fmt.tprintf("%s%s", mn, i.w & 1 != 0 ? ".i" : ".ni"), r(i.rt), i.rd)
		} else {
			out(b, "%-11s $%s, $%d", mn, r(i.rt), i.rd)
		}
	case .VU0:
		out(b, "%-11s 0x%X", "c2", i.w & 0x1ffffff)
	case .PLZCW:
		out(b, "%-11s $%s, $%s", mn, r(i.rd), r(i.rs))
	case .PABSW, .PABSH, .PEXT5, .PPAC5, .PREVH, .PEXEH, .PEXEW, .PROT3W, .PEXCH, .PEXCW, .PCPYH:
		out(b, "%-11s $%s, $%s", mn, r(i.rd), r(i.rt))
	case .PMFHL:
		F := [8]string{"lw", "uw", "slw", "lh", "sh", "", "", ""}
		out(b, "%-11s $%s", fmt.tprintf("pmfhl.%s", F[i.sa & 7]), r(i.rd))
	case .PMTHL:
		out(b, "%-11s $%s", "pmthl.lw", r(i.rs))
	case:
		// The three-register rest: SPECIAL ALU, movz/movn and MMI.
		out(b, "%-11s $%s, $%s, $%s", mn, r(i.rd), r(i.rs), r(i.rt))
	}
}

// A word the R5900 decoder does not know: an R3000 cop0 `rfe`, cop2 move
// or GTE load/store (PS1) by name; anything else as `.word`.
@(private = "file")
asm_other :: proc(b: ^strings.Builder, i: Insn) {
	op, base := i.w >> 26, GPR_NAMES[i.rs]
	switch {
	case op == 0x10 && i.rs == 16 && i.fn == 16:
		fmt.sbprint(b, "rfe")
	case op == 0x12 && (i.rs == 0 || i.rs == 4):
		fmt.sbprintf(b, "%-11s $%s, $%d", i.rs == 0 ? "mfc2" : "mtc2", GPR_NAMES[i.rt], i.rd)
	case op == 0x32 || op == 0x3a:
		off := i32(i16(i.imm))
		fmt.sbprintf(b, "%-11s $%d, %s0x%X($%s)", op == 0x32 ? "lwc2" : "swc2", i.rt, off < 0 ? "-" : "", abs(off), base)
	case:
		fmt.sbprintf(b, ".word 0x%08X", i.w)
	}
}
