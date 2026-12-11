// The fastmem window and its fault handler on Linux x86-64 (fastmem.odin
// has the design). Linux on arm64 compiles this file but never calls it:
// FASTMEM is false there.
package core

import "base:intrinsics"
import "core:sys/linux"
import "core:sys/posix"

// The window: the 4 GiB guest address space, then 64 KiB more, so an
// access that starts below 4 GiB and runs past it faults as well.
@(private = "file")
FM_SPAN :: 1 << 32 + 1 << 16

@(private = "file")
fm_base: uintptr

// n bytes of the window at guest address off, read-write and zero, a
// mapping of its own (rollback's userfaultfd registers a range of it as
// any other snap area). The window is reserved, none of it mapped, on the
// first call; one for the same range again gives it zero pages again.
fastmem_map :: proc(off, n: int) -> []u8 {
	assert(off >= 0 && n > 0 && off + n <= 1 << 32 && (off | n) % 4096 == 0, "fastmem: a range outside the window")
	if fm_base == 0 {
		p, err := linux.mmap(0, FM_SPAN, {}, {.PRIVATE, .ANONYMOUS, .NORESERVE})
		ensure(err == .NONE, "fastmem window")
		fm_base = uintptr(p)
	}
	p, err := linux.mmap(fm_base + uintptr(off), uint(n), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS, .NORESERVE, .FIXED})
	ensure(err == .NONE, "fastmem window")
	return ([^]u8)(p)[:n]
}

// Bytes of one site's thunk (fm_patch), and of the thunk room native_load
// maps after a fastmem blob's code: room for more sites than any game
// census found reaching registers (so3 290).
FASTMEM_THUNK :: 32
FASTMEM_ROOM :: 2048 * FASTMEM_THUNK

// A loaded blob with fault sites: its code at base, the thunk room from
// thunk_at (the next free thunk) to thunk_end, all of it a mapping of
// map_size bytes from base; the RAM test outside (Native_Code.outside).
@(private = "file")
Fm_Code :: struct {
	base, thunk_at, thunk_end: uintptr,
	map_size:                  uint,
	faults:                    []Native_Fault,
	outside:                   u32,
	next:                      ^Fm_Code,
}

// Blobs loaded with fault sites (the game's native code, each learned
// blob a run loads, mods), a list the handler walks with no lock: a node
// is linked in whole and never unlinked, only emptied (base 0) when its
// blob goes, for the next blob to take.
@(private = "file")
fm_codes: ^Fm_Code

@(private = "file")
fm_old: posix.sigaction_t // the SIGSEGV handler before ours

// Register code's fault sites with the handler, putting the handler in
// place first when it is not (once, or after another took SIGSEGV).
fastmem_add :: proc(code: ^Native_Code) {
	if len(code.faults) == 0 {return}
	cur: posix.sigaction_t
	posix.sigaction(.SIGSEGV, nil, &cur)
	if cur.sa_sigaction != fm_fault {
		act := posix.sigaction_t {
			sa_sigaction = fm_fault,
			sa_flags     = {.SIGINFO},
		}
		posix.sigemptyset(&act.sa_mask)
		ensure(posix.sigaction(.SIGSEGV, &act, &fm_old) == .OK, "fastmem: fault handler")
	}
	c := fm_codes
	for c != nil && c.base != 0 {c = c.next}
	if c == nil {
		c = new(Fm_Code, long_allocator())
		c.next = fm_codes
		intrinsics.atomic_store(&fm_codes, c)
	}
	end := code.base + uintptr(code_size(code.size))
	c.thunk_at, c.thunk_end = end, end + uintptr(code.room)
	c.map_size = uint(code_size(code.size) + code.room)
	c.faults, c.outside = code.faults, code.outside
	intrinsics.atomic_store(&c.base, code.base)
}

// Take code's fault sites from the handler, before its memory goes.
fastmem_remove :: proc(code: ^Native_Code) {
	for c := fm_codes; c != nil; c = c.next {
		if c.base == code.base && code.base != 0 {
			intrinsics.atomic_store(&c.base, 0)
			c.faults = nil
		}
	}
}

// A fault in a blob's code at one of its sites: the load reached memory
// the window does not map. The site is patched to jump to a thunk (fm_patch)
// and the load starts over there; with no room left, the cold path's call
// of the slow routine is made here, to return to done. A fault anywhere
// else puts the old handler back and returns, so the fault repeats and
// goes to it.
@(private = "file")
fm_fault :: proc "c" (sig: posix.Signal, info: ^posix.siginfo_t, uctx: rawptr) {
	// x86-64 ucontext_t: uc_flags, uc_link and uc_stack (24 bytes), then
	// mcontext's gregs, of which rsp is the 15th and rip the 16th.
	REG_RSP :: 15
	REG_RIP :: 16
	gregs := ([^]uintptr)(uintptr(uctx) + 40)
	rip := gregs[REG_RIP]
	for c := intrinsics.atomic_load(&fm_codes); c != nil; c = c.next {
		if c.base == 0 || rip < c.base || rip >= c.thunk_at {continue}
		off := u32(rip - c.base)
		lo, hi := 0, len(c.faults)
		for lo < hi {
			mid := (lo + hi) / 2
			if c.faults[mid].site < off {lo = mid + 1} else {hi = mid}
		}
		if lo == len(c.faults) || c.faults[lo].site != off {break}
		f := c.faults[lo]
		intrinsics.atomic_add(&fastmem_faults, 1)
		slow, done := c.base + uintptr(f.slow), rip + uintptr(f.done)
		if t := fm_patch(c, rip, slow, done); t != 0 {
			gregs[REG_RIP] = t
			return
		}
		sp := gregs[REG_RSP] - 8
		(^uintptr)(sp)^ = done
		gregs[REG_RSP], gregs[REG_RIP] = sp, slow
		return
	}
	posix.sigaction(sig, &fm_old, nil)
}

// The thunk of the load at site, at the next free one, and the site's
// first five bytes made a jmp to it; 0 when there is no room or the code
// cannot be made writable. The thunk is the checked form, out of line:
//
//	test eax, outside
//	jnz L
//	<the load, copied: 5 bytes, 6 for movdqu (f3)>
//	jmp site + its length
//	L: call slow
//	jmp done
//
// The whole mapping changes protection, never a page of it, so its huge
// pages stay whole; it stays executable throughout.
@(private = "file")
fm_patch :: proc "contextless" (c: ^Fm_Code, site, slow, done: uintptr) -> uintptr {
	t := c.thunk_at
	if t + FASTMEM_THUNK > c.thunk_end {return 0}
	if linux.mprotect(rawptr(c.base), c.map_size, {.READ, .WRITE, .EXEC}) != .NONE {return 0}
	put32 :: proc "contextless" (at: uintptr, v: u32) {intrinsics.unaligned_store((^u32)(at), v)}
	rel :: proc "contextless" (at, to: uintptr) {put32(at, u32(i32(i64(to) - i64(at + 4))))}
	n := uintptr(6 if (^u8)(site)^ == 0xf3 else 5)
	b := ([^]u8)(t)
	b[0] = 0xa9 // test eax, imm32
	put32(t + 1, c.outside)
	b[5], b[6] = 0x0f, 0x85 // jnz rel32
	l := t + 16 + n
	rel(t + 7, l)
	intrinsics.mem_copy_non_overlapping(rawptr(t + 11), rawptr(site), n)
	b[11 + n] = 0xe9 // jmp rel32
	rel(t + 12 + n, site + n)
	b[16 + n] = 0xe8 // call rel32
	rel(l + 1, slow)
	b[21 + n] = 0xe9
	rel(l + 6, done)
	(^u8)(site)^ = 0xe9
	rel(site + 1, t)
	linux.mprotect(rawptr(c.base), c.map_size, {.READ, .EXEC})
	c.thunk_at = t + FASTMEM_THUNK
	intrinsics.atomic_add(&fastmem_patched, 1)
	return t
}
