// ps-recomp: static recompiler from PS1 (R3000) and PS2 (R5900) machine code
// to Odin source.
//
// Usage: recomp <options.tsv>
//        recomp [--arch <x64_sysv|x64_win|arm64|wasm32>] <disc image> [<source dir>]
//        recomp --mod-api <options.tsv> <out dir>
//        recomp --asm <disc image | PS-X EXE | ELF> <hex address>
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
package recomp

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "mips"
import "native"
import "r3000"
import "r5900"

USAGE :: "usage: recomp <options.tsv> | recomp [--arch <x64_sysv|x64_win|arm64|wasm32>] <disc image> [<source dir>] | recomp --mod-api <options.tsv> <out dir> | recomp --asm <disc image | PS-X EXE | ELF> <hex address>"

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
		if len(args) != 3 {
			fmt.eprintln("usage: recomp --asm <disc image | PS-X EXE | ELF> <hex address>")
			os.exit(2)
		}
		asm_print(args[1], mips.parse_hex(args[2]))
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
		r5900.generate(o)
	case:
		mips.fail("%s: unknown backend %s", o.path, b)
	}
}

// --asm: the function holding addr in the executable at path (a PS-X EXE or
// ELF file, or a disc image's boot executable), as found by the backend's
// discovery, as GNU as text on stdout.
asm_print :: proc(path: string, addr: u32) {
	head: [8]u8
	if f, err := os.open(path); err == nil {
		_, _ = os.read(f, head[:])
		os.close(f)
	}
	o: mips.Options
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
