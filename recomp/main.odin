// ps-recomp: static recompiler from PS1 (R3000) and PS2 (R5900) machine code
// to Odin source.
//
// Usage: recomp <options.tsv>
//        recomp [--arch <x64_sysv|x64_win|arm64|wasm32>] <disc image> [<source dir>]
//        recomp --mod-api <options.tsv> <out dir>
//        recomp --asm [--symbols <map>] <disc image | PS-X EXE | ELF> <hex address>
//        recomp --names <disc image | ELF> --ref <ELF> [--ref <ELF>]... [--out <map>] [--check]
//
// The options file is a `key value` table; `backend` (r3000 or r5900)
// picks the console and the rest are that backend's options. Relative paths
// in it are relative to the working directory.
//
// A disc image (a .cue sheet, or a single-track .bin or .iso) alone needs no
// options: the executable SYSTEM.CNF names (PSX.EXE on a PS1 disc without
// one) is compiled to machine code for this host, or for the --arch given,
// and with a source directory to Odin source too. Code the executable loads
// from other files (PS1 overlays) is not found.
//
// --mod-api writes the options file's mod API, mod_api.h and mod.ld, into
// the out directory and compiles nothing (recomp/mips/mod_api.odin).
//
// --names names a stripped PS2 executable's SDK functions from reference
// ELFs that keep their symbols (recomp/r5900/names.odin): a report on
// stdout, the map (`name 0xADDR` lines) in --out. --check matches a
// symbol-keeping ELF as if stripped and scores the map against its symbols.
// --asm --symbols reads such a map; a symbol the ELF has wins.
package recomp

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "mips"
import "native"
import "r3000"
import "r5900"

USAGE :: "usage: recomp <options.tsv> | recomp [--arch <x64_sysv|x64_win|arm64|wasm32>] <disc image> [<source dir>] | recomp --mod-api <options.tsv> <out dir> | recomp --asm [--symbols <map>] <disc image | PS-X EXE | ELF> <hex address> | recomp --names <disc image | ELF> --ref <ELF>... [--out <map>] [--check]"

main :: proc() {
	args := os.args[1:]
	if len(args) >= 1 && args[0] == "--mod-api" {
		if len(args) != 3 {
			fmt.eprintln("usage: recomp --mod-api <options.tsv> <out dir>")
			os.exit(2)
		}
		o := mips.load_options(args[1])
		switch b := mips.option(o, "backend"); b {
		case "r3000":
			r3000.mod_api_write(o, args[2])
		case "r5900":
			r5900.mod_api_write(o, args[2])
		case:
			mips.fail("%s: unknown backend %s", o.path, b)
		}
		return
	}
	if len(args) >= 1 && args[0] == "--asm" {
		symbols := ""
		if len(args) == 5 && args[1] == "--symbols" {
			symbols = args[2]
			args = args[2:]
		}
		if len(args) != 3 {
			fmt.eprintln("usage: recomp --asm [--symbols <map>] <disc image | PS-X EXE | ELF> <hex address>")
			os.exit(2)
		}
		asm_print(args[1], mips.parse_hex(args[2]), symbols)
		return
	}
	if len(args) >= 1 && args[0] == "--names" {
		names_args(args[1:])
		return
	}
	arch := mips.HOST_ARCH
	if len(args) >= 2 && args[0] == "--arch" {
		arch = args[1]
		args = args[2:]
	}
	if len(args) < 1 || len(args) > 2 {
		fmt.eprintln(USAGE)
		os.exit(2)
	}
	o: mips.Options
	if strings.equal_fold(filepath.ext(args[0]), ".tsv") {
		if len(args) != 1 || len(os.args) != 2 {
			fmt.eprintln("usage: recomp <options.tsv>")
			os.exit(2)
		}
		o = mips.load_options(args[0])
	} else {
		// An options file names its own native_arch; the backend checks it.
		if _, ok := native.arch_of("recomp", arch); !ok {
			os.exit(2)
		}
		o = mips.disc_options(args[0], len(args) == 2 ? args[1] : "", arch)
	}
	switch b := mips.option(o, "backend"); b {
	case "r3000":
		r3000.generate(o)
	case "r5900":
		// A game repository's blob keeps the TRACE check: its build has
		// no key to tell a traced blob from an untraced one.
		r5900.trace_entries = true
		r5900.generate(o)
	case:
		mips.fail("%s: unknown backend %s", o.path, b)
	}
}

// --asm: the function holding addr in the executable at path (a PS-X EXE or
// ELF file, or a disc image's boot executable), as found by the backend's
// discovery, as GNU as text on stdout.
asm_print :: proc(path: string, addr: u32, symbols: string) {
	o := exe_options(path)
	img: mips.Image
	funcs: []^mips.Func
	names: map[u32]string
	ee := mips.option(o, "backend") == "r5900"
	if ee {
		img = mips.load_elf(o)
		found, _, _, _ := r5900.discover(o, img)
		funcs = found[:]
		raw, _ := mips.read_exe(o)
		names = mips.elf_symbols(raw)
	} else {
		img, funcs = r3000.exe_discover(o)
	}
	if symbols != "" {
		for a, n in mips.symbol_map_read(symbols, img) {
			if a not_in names {names[a] = n}
		}
	}
	// The function entered at addr, else the last one entered before it
	// whose range holds it.
	f: ^mips.Func
	for g in funcs {
		if g.entry == addr {
			f = g
			break
		}
		if mips.inside(g, addr) && g.entry <= addr && (f == nil || g.entry > f.entry) {f = g}
	}
	if f == nil {
		mips.fail("%s: no function holds %08x", path, addr)
	}
	// A symbol's function discovery left inside another (one no jal reaches).
	if _, named := names[addr]; named && f.entry != addr {
		f = r5900.asm_walk(img, addr, f.end)
	}
	b := strings.builder_make()
	r5900.asm_function(&b, img, f, names, ee)
	fmt.print(strings.to_string(b))
}

// The options for an executable alone, by its first bytes: a PS-X EXE, an
// ELF, else a disc image.
exe_options :: proc(path: string) -> (o: mips.Options) {
	head: [8]u8
	if f, err := os.open(path); err == nil {
		_, _ = os.read(f, head[:])
		os.close(f)
	}
	switch {
	case string(head[:]) == "PS-X EXE":
		o.values["backend"] = "r3000"
		o.values["exe"] = path
	case string(head[:4]) == "\x7fELF":
		o.values["backend"] = "r5900"
		o.values["exe"] = path
	case:
		o = mips.disc_options(path, "")
	}
	o.path = path
	o.values["quiet"] = "true"
	return
}

// --names <target> --ref <ELF>... [--out <map>] [--check], in any order
// after the target.
names_args :: proc(args: []string) {
	USAGE_NAMES :: "usage: recomp --names <disc image | ELF> --ref <ELF> [--ref <ELF>]... [--out <map>] [--check]"
	if len(args) < 1 {
		fmt.eprintln(USAGE_NAMES)
		os.exit(2)
	}
	refs: [dynamic]string
	out := ""
	check := false
	for i := 1; i < len(args); i += 1 {
		switch {
		case args[i] == "--check":
			check = true
		case args[i] == "--ref" && i + 1 < len(args):
			i += 1
			append(&refs, args[i])
		case args[i] == "--out" && i + 1 < len(args):
			i += 1
			out = args[i]
		case:
			fmt.eprintln(USAGE_NAMES)
			os.exit(2)
		}
	}
	o := exe_options(args[0])
	if len(refs) == 0 || mips.option(o, "backend") != "r5900" {
		fmt.eprintln(USAGE_NAMES, "(a PS2 target and at least one --ref)")
		os.exit(2)
	}
	r5900.names_main(o, refs[:], out, check)
}
