package ps2_kernel

import "ps:core"

@(require) import cpu "../cpu" // used only when !FLAT

// A native build goes on from a FLAT build's state file (core
// state_cross_resume): each thread's flat run (Flat_Ctx, which the file
// holds) becomes a coroutine, as thread_main and its host frames would have
// made it. The coroutine rebuilds the run's calls as interpreted runs, one
// host frame per call, each returning where its call's record says
// (cross_chain, the EE interpreter's), then the thread goes on as
// thread_main's does. The current thread's coroutine first finishes the
// events check the snapshot was taken in, then the idle around it, if one
// was on (flat_idle).
when !core.FLAT {
	// One thread's run, copied out of flat before the load frees it. On the
	// emulated heap, as the coroutine that reads it: a snapshot holds both.
	Cross_Run :: struct {
		t:           ^Thread,
		pc, depth:   u32,
		enter, back: bool,
		end:         Flat_End,
		ra, ra_sp:   u32,
		ret, sp:     []u32,
		// Blocked in a syscall that returns its wait_result (flat.wait).
		wait:        bool,
		// The thread current at the snapshot: in run_events, with its
		// locals and the idle around it.
		current:     bool,
		dirty:       u32,
		idle:        Flat_Idle,
		idle_status: u32,
	}

	// The EE interpreter's resume of r's calls (ps2 interp_cross): returns
	// as the run's outermost call returns. Host state, set by ps2's init.
	cross_chain: proc(r: ^Cross_Run)

	// Why the FLAT state now loaded is no state this build goes on from, or
	// "": a switch or a deleted thread's free pending (flat_commit's), a
	// guest call from the host open, or a run deeper than the native
	// interpreter's host stack holds (cpu.INTERP_DEPTH_MAX). marks: the
	// return address bits that make a record one this build cannot resume
	// (ps2's FLAT_MOD_MARK).
	cross_refuse :: proc(marks: u32) -> (why: string, id: i32) {
		if flat.from != nil {return "a thread switch was pending", flat.from.id}
		if k.dead != nil {return "a deleted thread was not yet freed", k.dead.id}
		if flat.nest_depth > 0 {return "a guest call from the host was running", k.current.id}
		for t in k.threads[:k.thread_end] {
			if t == nil || t.status == .Dormant && t != k.current {continue}
			x := &flat.ee[t.id]
			if x.depth >= cpu.INTERP_DEPTH_MAX {return "a thread's calls are past cpu.INTERP_DEPTH_MAX", t.id}
			if int(x.depth) > len(x.ret) {return "a thread's call records are cut short", t.id}
			for r in x.ret[:x.depth] {
				if r & marks != 0 {return "a hooked call (a mod's) was open", t.id}
			}
		}
		return "", 0
	}

	// Make every thread's coroutine from its flat run; returns the current
	// thread's, which the console resumes. The flat state itself is freed
	// and zeroed after (core state_cross_finish).
	cross_resume :: proc() -> ^core.Coroutine {
		cur: ^core.Coroutine
		k.exec.dead_co = nil
		exec_cross()
		for t in k.threads[:k.thread_end] {
			if t == nil {continue}
			t.co = nil
			current := t == k.current
			if t.status == .Dormant && !current {continue}
			x := &flat.ee[t.id]
			// The record and its call arrays are the coroutine's own
			// (co_create_owned): co_kill frees them, even when the thread
			// is deleted before its run returns.
			head := (size_of(Cross_Run) + 15) &~ 15
			t.co = core.co_create_owned(cross_run, head + 2 * int(x.depth) * size_of(u32), core.emu_allocator())
			r := (^Cross_Run)(t.co.arg)
			r^ = {
				t       = t,
				pc      = x.pc,
				depth   = x.depth,
				enter   = x.enter,
				back    = x.back,
				end     = x.end,
				ra      = x.ra,
				ra_sp   = x.ra_sp,
				wait    = flat.wait[t.id],
				current = current,
			}
			if x.depth > 0 {
				words := ([^]u32)(uintptr(r) + uintptr(head))
				r.ret = words[:x.depth]
				r.sp = words[x.depth:2 * x.depth]
				copy(r.ret, x.ret[:x.depth])
				copy(r.sp, x.sp[:x.depth])
			}
			if current {
				r.dirty, r.idle, r.idle_status = flat.dirty, flat.idle, flat.idle_status
			}
			if current {cur = t.co}
		}
		return cur
	}

	// A thread's coroutine after a FLAT build's state loaded (cross_resume).
	@(private = "file")
	cross_run :: proc(arg: rawptr) {
		r := (^Cross_Run)(arg)
		t := r.t
		reap()
		if r.current {
			// The rest of the events check the snapshot was taken in
			// (run_events), then of flat_idle's wait, which reschedule's
			// idle takes up: the status it saved comes back first.
			cpu.in_interrupt = true
			run_events_rest(nil, r.dirty, cpu.state.cycles, true)
			if r.idle == .On {cpu.state.cop0[12] = r.idle_status}
			if r.idle != .None {reschedule()}
		}
		if r.wait {cpu.reg(&cpu.state.r, 2).d[0] = u64(i64(t.wait_result))}
		ended := t.status == .Dormant
		if !ended {
			cross_chain(r)
			switch r.end {
			case .Thread:
			case .Main: cpu.fatal("entry returned")
			case .Exec: cpu.fatal("program %08x started by ExecPS2 returned", t.entry)
			case .Call: cpu.fatal("thread %d: a host call's run resumed as a thread", t.id)
			}
		}
		// r is the coroutine's own (co_create_owned): co_kill frees it.
		if !ended {
			t.status = .Dormant
			reschedule()
		}
		thread_main(t)
	}
}
