// The generated tests' second step (vu_macro, vu_micro, ee_emit): build
// and run the cases package they wrote, reusing the last build when
// nothing it is built from changed.
//
// The build of a generated package took most of such a test's time (about
// 7 s of vu_macro's 9). A run that builds stores a key beside the binary:
// a hash of the odin version, the build command, and every file the build
// reads from this repository, that is the .odin files of the cases package
// and of each package it reaches through ps: and relative imports, and each
// file one of them #loads. A run whose key matches the stored one runs the stored
// binary instead of building it again. The core: and base: packages come
// with the odin version.
//
// The cases are built -o:speed: with the build cached, the optimised one
// (seconds longer, paid once per change) runs the cases two to three times
// faster.
//
//	if e := gencases.run(CASES_DIR, DIR + "/../..", out, "-o:speed"); e != "" {fail("%s", e)}
package gencases

import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "ps:tests/capture"

// Build the package in dir (ps: is root) to out, with flags added to the
// build command (so they are in the key), and run it, or run out as a past
// run built it when the key matches. "" when the cases ran and
// passed, else what went wrong.
run :: proc(dir, root, out: string, flags: ..string) -> string {
	ta := context.temp_allocator
	base := []string{"odin", "run", dir, strings.concatenate({"-collection:ps=", root}, ta), strings.concatenate({"-out:", out}, ta), "-keep-executable"}
	command := slice.concatenate([][]string{base, flags}, ta)
	key_path := strings.concatenate({out, ".key"}, ta)
	key, key_err := build_key(dir, root, command)
	if key_err == "" && os.exists(out) {
		old, _ := os.read_entire_file(key_path, context.temp_allocator)
		if string(old) == key {
			return wait({command = {out}, stdout = os.stdout, stderr = os.stderr})
		}
	}
	// odin exits 0 on some build errors (an -out: without .exe on Windows),
	// so a missing binary afterwards fails the test. Remove any stale one
	// first, and its key; -keep-executable leaves the new one to check.
	_ = os.remove(out)
	_ = os.remove(key_path)
	if e := wait({command = command, stdout = os.stdout, stderr = os.stderr}); e != "" {return e}
	if !os.exists(out) {return fmt.tprintf("cases not built: %s", out)}
	if key_err == "" {_ = os.write_entire_file(key_path, transmute([]u8)key)}
	return ""
}

@(private)
wait :: proc(desc: os.Process_Desc) -> string {
	p, err := os.process_start(desc)
	if err != nil {return fmt.tprintf("odin run: %v", err)}
	st, werr := os.process_wait(p)
	if werr != nil {return fmt.tprintf("odin run: %v", werr)}
	if !st.success {return fmt.tprintf("cases failed (exit %d)", st.exit_code)}
	return ""
}

// The build's key, or "" and why it cannot be made (the build then runs
// and stores no key).
@(private)
build_key :: proc(dir, root: string, command: []string) -> (key: string, err: string) {
	context.allocator = context.temp_allocator
	_, version, _, verr := capture.exec({command = {"odin", "version"}}, context.temp_allocator)
	if verr != nil {return "", fmt.tprintf("odin version: %v", verr)}
	files: [dynamic]string
	seen: map[string]bool
	todo: [dynamic]string
	append(&todo, dir)
	seen[dir] = true
	for len(todo) > 0 {
		pkg := pop(&todo)
		entries, rerr := os.read_all_directory_by_path(pkg, context.temp_allocator)
		if rerr != nil {return "", fmt.tprintf("read %s: %v", pkg, rerr)}
		for e in entries {
			if e.type != .Regular || !strings.has_suffix(e.name, ".odin") {continue}
			append(&files, e.fullpath)
			text, ferr := os.read_entire_file(e.fullpath, context.temp_allocator)
			if ferr != nil {return "", fmt.tprintf("read %s: %v", e.fullpath, ferr)}
			s := string(text)
			for line in strings.split_lines_iterator(&s) {
				// import "ps:a/b", or a relative import "../c".
				p, ok := quoted_after(line, "\"")
				if ok && strings.has_prefix(strings.trim_left_space(line), "import") && (strings.has_prefix(p, "ps:") || strings.has_prefix(p, ".")) {
					imp: string
					if strings.has_prefix(p, "ps:") {
						imp, _ = filepath.join({root, p[3:]})
					} else {
						imp, _ = filepath.join({pkg, p})
					}
					if !seen[imp] {
						seen[imp] = true
						append(&todo, imp)
					}
				}
				rest := line
				for {
					i := strings.index(rest, "#load(\"")
					if i < 0 {break}
					rest = rest[i + len("#load(\""):]
					j := strings.index_byte(rest, '"')
					if j < 0 {break}
					loaded, _ := filepath.join({pkg, rest[:j]})
					append(&files, loaded)
					rest = rest[j:]
				}
			}
		}
	}
	slice.sort(files[:])
	h, _ := xxhash.XXH3_create_state()
	defer xxhash.XXH3_destroy_state(h)
	xxhash.XXH3_128_reset(h)
	xxhash.XXH3_128_update(h, version)
	for c in command {
		xxhash.XXH3_128_update(h, transmute([]u8)c)
		xxhash.XXH3_128_update(h, {0})
	}
	for f in files {
		data, ferr := os.read_entire_file(f, context.temp_allocator)
		if ferr != nil {return "", fmt.tprintf("read %s: %v", f, ferr)}
		xxhash.XXH3_128_update(h, transmute([]u8)f)
		xxhash.XXH3_128_update(h, {0})
		xxhash.XXH3_128_update(h, data)
	}
	return fmt.tprintf("%032x\n", xxhash.XXH3_128_digest(h)), ""
}

// The text from after open up to the next ", if any.
@(private)
quoted_after :: proc(line, open: string) -> (string, bool) {
	i := strings.index(line, open)
	if i < 0 {return "", false}
	rest := line[i + len(open):]
	j := strings.index_byte(rest, '"')
	if j < 0 {return "", false}
	return rest[:j], true
}
