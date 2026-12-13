#+build linux
package play

import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

foreign import libc "system:c"

// posix_spawn_file_actions_t, held whole: 80 bytes in glibc and musl, a
// pointer in bionic.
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

// Start command (its first word the executable's path) with this process's
// environment, its stdin /dev/null and its stdout this process's stderr, as
// os.process_start would; through posix_spawn, which glibc runs with a
// vfork-like clone, so a big run's page tables are not copied as fork's
// are. The child is waited for and killed as os.process_start's is.
@(private)
midload_spawn :: proc(command: []string) -> (os.Process, os.Error) {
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
	if e := posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0); e != .NONE {return {}, os.Platform_Error(i32(e))}
	if e := posix_spawn_file_actions_adddup2(&fa, 2, 1); e != .NONE {return {}, os.Platform_Error(i32(e))}
	pid: posix.pid_t
	if e := posix.posix_spawn(&pid, argv[0], &fa, nil, raw_data(argv), raw_data(envp)); e != .NONE {return {}, os.Platform_Error(i32(e))}
	p, err := os.process_open(int(pid))
	if err != nil {
		_ = linux.kill(linux.Pid(pid), .SIGKILL)
		status: u32
		_, _ = linux.wait4(linux.Pid(pid), &status, {}, nil)
		return {}, err
	}
	return p, nil
}

// prctl's PR_SET_PDEATHSIG (linux/prctl.h): the signal sent to this
// process when its parent ends.
@(private = "file")
PR_SET_PDEATHSIG :: 1

// Have this process killed when its parent ends, then whether that parent
// is still pid: one gone before the signal was set has left this process
// adopted, with another parent.
@(private)
midload_die_with :: proc(pid: int) -> bool {
	_ = linux.prctl(PR_SET_PDEATHSIG, uint(linux.Signal.SIGKILL), 0, 0, 0)
	return int(linux.getppid()) == pid
}

// Whether no process has pid.
@(private)
midload_pid_gone :: proc(pid: int) -> bool {
	return linux.kill(linux.Pid(pid), linux.Signal(0)) == .ESRCH
}
