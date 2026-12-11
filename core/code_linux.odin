// Executable memory on Linux, mapped with the raw syscall.
package core

import "core:sys/linux"

// `code` copied into new memory that can run and not be written, with
// slots written at slots_at as code_slots does. On arm64
// the kernel makes the instruction cache coherent when the page becomes
// executable. `extra` bytes (a page multiple) of zeroes follow the code in
// the same mapping: fastmem writes its load thunks there.
map_code :: proc(code: []u8, slots: []u64 = nil, slots_at := 0, extra := 0) -> rawptr {
	n := uint(code_size(len(code)) + extra)
	page, err := linux.mmap(0, n, {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS})
	ensure(err == .NONE, "code memory")
	// Huge pages for code a run jumps all over (a game's blob is tens of
	// MB), also when the process keeps them to memory that asks (play's
	// thp_advised_only). A kernel without THP refuses it; pages stay small.
	_ = linux.madvise(page, n, .HUGEPAGE)
	copy(([^]u8)(page)[:len(code)], code)
	code_slots(([^]u8)(page)[:len(code)], slots, slots_at)
	ensure(linux.mprotect(page, n, {.READ, .EXEC}) == .NONE, "code memory")
	return page
}

// Free memory from map_code; n is the length of the code it was given and
// extra the room it asked for.
unmap_code :: proc(base: rawptr, n: int, extra := 0) {
	ensure(linux.munmap(base, uint(code_size(n) + extra)) == .NONE, "code memory")
}
