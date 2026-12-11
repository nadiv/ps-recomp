package core

import "core:sys/linux"

// `n` bytes of zeroed memory, committed as it is used.
@(private)
snap_map :: proc(n: int) -> []u8 {
	base, err := linux.mmap(0, uint(n), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS, .NORESERVE})
	assert(err == .NONE, "snapshot memory")
	return ([^]u8)(base)[:n]
}

// Give the heap's free pages back to the system. A state load's buffers,
// freed, stayed resident under glibc: Nicktoons kept 34 MB of free heap of
// 46 MB after one (RSS 225 -> 204 MiB with this).
@(private)
heap_trim :: proc() {malloc_trim(0)}

foreign import libc "system:c"
@(default_calling_convention = "c")
foreign libc {
	malloc_trim :: proc(pad: uint) -> i32 ---
}
