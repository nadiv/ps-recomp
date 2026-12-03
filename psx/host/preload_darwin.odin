// Background machines on macOS: fork(), as on Linux.
//
// macOS has no prctl(PR_SET_PDEATHSIG), so a child outliving its parent is
// ended another way: the child watches its parent pid (getppid) at each
// preload_ended poll and exits when it has been reparented. A load that
// outlives the game still costs at most one poll interval, and preload_kill
// takes it at once when the parent is alive to ask.
package psx_host

import "core:sys/posix"

import "ps:core"
import spu "../spu"
import render "../render"
import io "../io"

// Fork a child. In the parent, returns its pid; in the child, 0. ok is
// false when the fork failed.
preload_fork :: proc() -> (pid: i32, ok: bool) {
	render.raster_sync()
	// The child mixes on its own thread alone, from where the parent's mix
	// stands.
	spu.spu_sync()
	parent := posix.getpid()
	// libc's fork, not a raw syscall: it runs the atfork handlers SDL and
	// the C library's own locks rely on.
	p := posix.fork()
	if p < 0 {
		return 0, false
	}
	if p == 0 {
		// A parent that went away between the fork and here: end now.
		if posix.getppid() != parent {
			posix._exit(0)
		}
		io.preload_child = true
		core.host_writes_off = true
		render.gpu_fork_child()
		core.audio.dev = 0
		core.audio.dump = nil
		// The input record is the parent's: the child's own pad reads would
		// land in it out of order.
		record_close()
	}
	return i32(p), true
}

// End the child at once, running no exit handlers of the parent's (window,
// sound, files).
preload_exit :: proc() -> ! {
	posix._exit(0)
}

// Whether the child `pid` has ended; reaps it when it has.
preload_ended :: proc(pid: i32) -> bool {
	status: i32
	ended := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
	return ended != 0
}

// Stop the child `pid` and reap it.
preload_kill :: proc(pid: i32) {
	posix.kill(posix.pid_t(pid), .SIGKILL)
	status: i32
	posix.waitpid(posix.pid_t(pid), &status, {})
}

// Memory of `size` bytes the parent and every later child share, zeroed.
preload_shared :: proc(size: int) -> rawptr {
	p := posix.mmap(nil, uint(size), {.READ, .WRITE}, {.SHARED, .ANONYMOUS})
	return p == posix.MAP_FAILED ? nil : p
}
