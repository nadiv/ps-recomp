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
// Bionic has no malloc_trim: its allocator purges with mallopt(M_PURGE).
@(private)
heap_trim :: proc() {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		mallopt(M_PURGE, 0)
	} else {
		malloc_trim(0)
	}
}

foreign import libc "system:c"
when ODIN_PLATFORM_SUBTARGET == .Android {
	// <malloc.h>, API 28.
	@(private = "file")
	M_PURGE :: -101

	@(private = "file", default_calling_convention = "c")
	foreign libc {
		mallopt :: proc(param: i32, value: i32) -> i32 ---
	}
} else {
	@(default_calling_convention = "c")
	foreign libc {
		malloc_trim :: proc(pad: uint) -> i32 ---
	}
}
