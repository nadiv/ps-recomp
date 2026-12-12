#+build !wasi
// A native build's mid-run learned compile (midload_learned.odin): a child
// of this executable (`play --learned-midload <psx | ee> <records> <out>
// <parent pid>`) compiles the records from one temporary file into another
// (ps-learn-<run pid>-*), both removed once the blob is loaded, at exit and
// on a fatal error (core.fatal_cleanup). On Linux the child dies with the
// run (midload_child), and a run removes the temporary files of runs that
// ended without removing theirs (midload_tmp_sweep).
//
// What comes before the child, reading and compacting the records, picking
// the ones to compile and writing them out, runs on a thread of its own
// (midlearn_work), so the vblank that starts a compile does not wait for it
// (gt4's race: 5 to 11 ms on the play thread, card 151). The play thread
// starts that thread, and at the first later poll that sees it done starts
// the child (a posix_spawn, well under a millisecond): the child's death
// signal (midload_die_with) is tied to the thread that started it, and
// would come when that thread ends, so it is never that short-lived one.
// The blob is loaded at a later poll, as before.
package play

import "core:fmt"
import "core:mem/virtual"
import "core:os"
@(require) import "core:strconv" // MIDLEARN_LATE, COMMIT=test only
import "core:sync"
import "core:thread"
import "core:time"
import "ps:core"

// The prefix of the compile's temporary files, before the run's pid.
@(private = "file")
MIDLEARN_TMP :: "ps-learn-"

@(private = "file")
mln: struct {
	self:    string, // this executable
	child:   os.Process,
	spawned: bool, // the child was started and not yet waited for
	records: string, // the compile's records (a LEARN stream)
	out:     string, // its blob
	// The thread making the compile ready (midlearn_work), until the play
	// thread has joined it; done (atomic) once it has ended; size: what it
	// reads of the records file; temp: its temporary allocator's memory,
	// mapped for it and unmapped when it ends, so what it read and compacted
	// is given back (a malloc-backed one, in its own malloc arena, kept
	// about 17 MiB of gt4's resident); ready: it wrote the records out, and
	// the play thread is to start the child.
	worker:  ^thread.Thread,
	temp:    virtual.Arena,
	done:    bool,
	ready:   bool,
	size:    i64,
	late:    int, // COMMIT=test, MIDLEARN_LATE: the polls in the background still to say .Running
	hold:    bool, // COMMIT=test, MIDLEARN_LATE: the thread making the compile ready lives MIDLEARN_HOLD longer
}

// How much longer MIDLEARN_LATE keeps the thread making the compile ready.
@(private = "file")
MIDLEARN_HOLD :: 200 * time.Millisecond

// Find this executable and remove what runs that ended left; false, after
// a message, when there is no executable to start.
@(private)
midlearn_host_init :: proc() -> bool {
	self, err := os.get_executable_path(context.allocator)
	if err != nil {
		fmt.eprintln("play: mid-run learned loading off, cannot find this executable:", err)
		return false
	}
	mln = {self = self}
	midload_tmp_sweep(MIDLEARN_TMP)
	return true
}

// Start a thread making the compile ready from the records file as it is
// now (its size, taken here).
@(private)
midlearn_host_begin :: proc() -> Midload_Start {
	assert(mln.worker == nil, "play: a mid-run learned compile is still being made ready")
	size, ok := midlearn_size()
	if !ok {return .Not}
	mln.size = size
	mln.spawned = false
	mln.ready = false
	when core.COMMIT == "test" {
		mln.late = strconv.parse_int(core.env("MIDLEARN_LATE")) or_else 0
		mln.hold = mln.late > 0
	}
	sync.atomic_store_explicit(&mln.done, false, .Relaxed)
	if err := virtual.arena_init_growing(&mln.temp); err != nil {
		fmt.eprintln("play: mid-run learned compile: no memory for it:", err)
		return .Not
	}
	mln.worker = thread.create(midlearn_work)
	if mln.worker == nil {
		virtual.arena_destroy(&mln.temp)
		fmt.eprintln("play: mid-run learned compile: cannot start a thread")
		return .Not
	}
	// Its temporary allocator is its own, never the play thread's (that
	// one is freed at every vblank).
	ctx := context
	ctx.temp_allocator = virtual.arena_allocator(&mln.temp)
	mln.worker.init_context = ctx
	thread.start(mln.worker)
	return .Started
}

@(private = "file")
midlearn_work :: proc(_: ^thread.Thread) {
	mln.ready = midlearn_prep(mln.size) == .Started
	when core.COMMIT == "test" {
		// MIDLEARN_LATE: this thread would outlive the child's start, were
		// it the thread starting it, and its end kill the child (the
		// MIDLOAD_CHILD_SLEEP child of tests/play outlives it).
		if mln.hold {time.sleep(MIDLEARN_HOLD)}
	}
	virtual.arena_destroy(&mln.temp)
	sync.atomic_store_explicit(&mln.done, true, .Release)
}

// Wait for the thread making the compile ready, if one is running.
@(private)
midlearn_host_join :: proc() {
	if mln.worker == nil {return}
	thread.join(mln.worker)
	thread.destroy(mln.worker)
	mln.worker = nil
}

// Write mlrn's stream to a new temporary file, for a child to compile into
// another, started by the play thread (midlearn_host_spawn).
@(private)
midlearn_host_ready :: proc() -> Midload_Start {
	ok: bool
	if mln.records, ok = midload_tmp(MIDLEARN_TMP, ".rec", "learned compile"); !ok {
		midlearn_clear()
		return .Not
	}
	if mln.out, ok = midload_tmp(MIDLEARN_TMP, ".bin", "learned compile"); !ok {
		midlearn_clear()
		return .Not
	}
	if err := os.write_entire_file(mln.records, mlrn.stream[:]); err != nil {
		fmt.eprintln("play: mid-run learned compile: cannot write", mln.records, err)
		midlearn_clear()
		return .Not
	}
	return .Started
}

// On the play thread, start the child compiling the records file
// midlearn_host_ready wrote.
@(private = "file")
midlearn_host_spawn :: proc() -> Midload_Start {
	ppid := fmt.tprint(os.get_pid())
	command := []string{mln.self, "--learned-midload", learned_files(mlrn.cpu).name, mln.records, mln.out, ppid}
	err: os.Error
	when ODIN_OS == .Linux {
		mln.child, err = midload_spawn(command)
	} else {
		mln.child, err = os.process_start({command = command, stdout = os.stderr, stderr = os.stderr})
	}
	if err != nil {
		fmt.eprintln("play: mid-run learned compile: cannot start the child:", err)
		midlearn_clear()
		return .Not
	}
	mln.spawned = true
	return .Started
}

// Wait up to timeout for the thread making the compile ready, then start
// the child and wait for it, taking its blob when it has ended.
@(private)
midlearn_host_poll :: proc(timeout: time.Duration) -> Midload_Poll {
	when core.COMMIT == "test" {
		// MIDLEARN_LATE=n: in the background, the compile is taken n polls
		// (vblanks) after its start at the earliest, as one that took that
		// long would be (tests/play).
		if timeout == 0 && mln.late > 0 {
			mln.late -= 1
			return .Running
		}
	}
	if mln.worker != nil {
		if timeout == 0 && !sync.atomic_load_explicit(&mln.done, .Acquire) {return .Running}
		midlearn_host_join()
	}
	if mln.ready {
		mln.ready = false
		if midlearn_host_spawn() != .Started {return .Idle}
	}
	if !mln.spawned {return .Idle}
	state, err := os.process_wait(mln.child, timeout)
	switch {
	case err == os.General_Error.Timeout:
		return .Running
	case err != nil:
		fmt.eprintln("play: mid-run learned compile: cannot wait for the child:", err)
		return .Lost
	}
	mln.spawned = false
	if !state.exited || state.exit_code != 0 {
		fmt.eprintfln("play: mid-run learned compile failed (%s)", midload_ended(state))
		midlearn_cleanup()
		return .Failed
	}
	start := time.tick_now()
	blob, rerr := os.read_entire_file(mln.out, context.allocator)
	if rerr != nil || len(blob) == 0 {
		fmt.eprintln("play: mid-run learned compile failed: no blob in", mln.out, rerr)
		delete(blob)
		midlearn_cleanup()
		return .Failed
	}
	defer delete(blob)
	return midlearn_take(blob, start)
}

// Wait for the thread making the compile ready, then kill the child and
// wait for it to end; false when it cannot be waited for, and may still
// run.
@(private)
midlearn_host_stop :: proc(_: bool) -> bool {
	midlearn_host_join()
	mln.ready = false
	if !mln.spawned {return true}
	_ = os.process_kill(mln.child)
	if _, err := os.process_wait(mln.child); err != nil {
		fmt.eprintln("play: mid-run learned loading off: a compile child cannot be waited for:", err)
		return false
	}
	mln.spawned = false
	return true
}

@(private)
midlearn_host_clear :: proc() {
	midload_tmp_remove(&mln.records)
	midload_tmp_remove(&mln.out)
}
