// Coroutine stacks on Linux, mapped with the raw syscall.
package core

@(require) import "core:sys/linux" // used only without FLAT

// Not under FLAT, which has no coroutines (coroutine.odin).
when !FLAT {
	@(private)
	co_map_stack :: proc(n: int) -> rawptr {
		stack, err := linux.mmap(0, uint(n), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS})
		assert(err == .NONE, "coroutine stack")
		// Small pages only: with transparent huge pages on, the first touch of
		// a stack's top faulted in a whole 2 MiB page, and Nicktoons' 15 stacks
		// held 30 MiB for a few KiB each. A failure here costs only memory.
		_ = linux.madvise(stack, uint(n), .NOHUGEPAGE)
		return stack
	}
}
