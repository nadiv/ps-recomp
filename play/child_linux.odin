#+build linux
// Starting and waiting for a child of this executable (the conversion,
// --convert-vu and the mid-run learned compile), on Linux.
package play

import "core:io"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"

foreign import libc "system:c"

// posix_spawn_file_actions_t, held whole: 80 bytes in glibc and musl, a
// pointer in bionic.
// The handle of a process of its pid alone, os's own PIDFD_UNASSIGNED (which
// is private to it): os.process_wait then waits on the pid.
@(private = "file")
PIDFD_UNASSIGNED :: ~uintptr(0)

@(private = "file")
Spawn_Actions :: struct #align (8) {
	_: [80]u8,
}

@(private = "file", default_calling_convention = "c")
foreign libc {
	posix_spawn_file_actions_init :: proc(fa: ^Spawn_Actions) -> posix.Errno ---
	posix_spawn_file_actions_destroy :: proc(fa: ^Spawn_Actions) -> posix.Errno ---
	posix_spawn_file_actions_adddup2 :: proc(fa: ^Spawn_Actions, fd, newfd: i32) -> posix.Errno ---
	posix_spawn_file_actions_addopen :: proc(fa: ^Spawn_Actions, fd: i32, path: cstring, oflag: i32, mode: u32) -> posix.Errno ---
}

// Start command (its first word the executable's path) with its stdout and
// stderr out and its stdin /dev/null, as os.process_start({command, stdout
// = out, stderr = out}) does. On Android through child_spawn: Odin's
// process_start execs with execveat, which an app's seccomp filter need
// not allow and a native bridge (libndk_translation) does not have, where
// posix_spawn execs with execve, as every app's fork and exec does.
@(private)
child_start :: proc(command: []string, out: ^os.File) -> (os.Process, os.Error) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		return child_spawn(command, out)
	} else {
		return os.process_start({command = command, stdout = out, stderr = out})
	}
}

// Start command as child_start, through posix_spawn, which glibc runs with
// a vfork-like clone, so a big run's page tables are not copied as fork's
// are. The child is waited for (child_wait) and killed as os.process_start's
// is. Where its pidfd cannot be opened (pidfd_open is ENOSYS under a native
// bridge) it is a process of its pid alone, which child_wait waits for.
@(private)
child_spawn :: proc(command: []string, out: ^os.File) -> (os.Process, os.Error) {
	argv := make([]cstring, len(command) + 1, context.temp_allocator)
	for s, i in command {argv[i] = strings.clone_to_cstring(s, context.temp_allocator)}
	env, eerr := os.environ(context.temp_allocator)
	if eerr != nil {return {}, eerr}
	envp := make([]cstring, len(env) + 1, context.temp_allocator)
	for s, i in env {envp[i] = strings.clone_to_cstring(s, context.temp_allocator)}
	fa: Spawn_Actions
	if e := posix_spawn_file_actions_init(&fa); e != .NONE {return {}, os.Platform_Error(i32(e))}
	defer posix_spawn_file_actions_destroy(&fa)
	O_RDONLY :: 0
	ofd := i32(os.fd(out))
	if e := posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0); e != .NONE {return {}, os.Platform_Error(i32(e))}
	if e := posix_spawn_file_actions_adddup2(&fa, ofd, 1); e != .NONE {return {}, os.Platform_Error(i32(e))}
	if ofd != 2 {
		if e := posix_spawn_file_actions_adddup2(&fa, ofd, 2); e != .NONE {return {}, os.Platform_Error(i32(e))}
	}
	pid: posix.pid_t
	if e := posix.posix_spawn(&pid, argv[0], &fa, nil, raw_data(argv), raw_data(envp)); e != .NONE {return {}, os.Platform_Error(i32(e))}
	p, err := os.process_open(int(pid))
	if err == io.Error.Unsupported {
		return {pid = int(pid), handle = PIDFD_UNASSIGNED}, nil
	}
	if err != nil {
		_ = linux.kill(linux.Pid(pid), .SIGKILL)
		status: u32
		_, _ = linux.wait4(linux.Pid(pid), &status, {}, nil)
		return {}, err
	}
	return p, nil
}

// The step between child_wait's looks at a process of its pid alone.
@(private = "file")
CHILD_POLL :: 10 * time.Millisecond

// os.process_wait(p, timeout). A process of its pid alone (child_spawn) is
// looked at every CHILD_POLL until timeout instead: os.process_wait would
// wait for a SIGCHLD in this thread, which the kernel may give any other.
@(private)
child_wait :: proc(p: os.Process, timeout: time.Duration) -> (os.Process_State, os.Error) {
	if p.handle != PIDFD_UNASSIGNED || timeout <= 0 {
		return os.process_wait(p, timeout)
	}
	start := time.tick_now()
	for _ in 0 ..= int(timeout / CHILD_POLL) {
		state, err := os.process_wait(p, 0)
		if err != os.General_Error.Timeout || time.tick_since(start) >= timeout {
			return state, err
		}
		time.sleep(CHILD_POLL)
	}
	return os.process_wait(p, 0)
}
