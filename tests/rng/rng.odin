// A buffered front for the default random generator (chacha8): the same
// bytes in the same order, drawn from it 64 KiB at a time. Tests built
// unoptimised that draw millions of values spent most of their time in the
// default generator's per-call path (its asserts, a slice, the refill
// check); this one serves a read with one copy. Like the default, a read
// uses whole 8-byte words: one of 5 bytes skips the other 3.
//
//	context.random_generator = rng.generator()
//	rand.reset(SEED) // as before: the stream is unchanged
package rng

import "base:intrinsics"
import "base:runtime"

@(private)
BUF :: 1 << 16

// Per thread, as the default generator's state is. left counts the bytes
// not yet served, from the end of buf: zero (empty) at a thread's start.
@(private, thread_local)
buf: [BUF]byte
@(private, thread_local)
left: int

generator :: proc "contextless" () -> runtime.Random_Generator {
	return {procedure = gen_proc}
}

@(private)
gen_proc :: proc(data: rawptr, mode: runtime.Random_Generator_Mode, p: []byte) {
	switch mode {
	case .Read:
		if len(p) == 8 && left > 0 {
			#no_bounds_check {
				intrinsics.unaligned_store((^u64)(raw_data(p)), intrinsics.unaligned_load((^u64)(&buf[BUF - left])))
			}
			left -= 8
			return
		}
		take(p)
	case .Reset:
		runtime.default_random_generator_proc(nil, .Reset, p)
		left = 0
	case .Query_Info:
		runtime.default_random_generator_proc(nil, .Query_Info, p)
	}
}

// The slow path: any length, refilling as it goes, then the read's padding
// to a whole word. left stays a multiple of 8 and BUF is one.
@(private)
take :: proc(p: []byte) {
	done := 0
	for done < len(p) { 	// each pass copies at least 1 byte
		if left == 0 {
			runtime.default_random_generator_proc(nil, .Read, buf[:])
			left = BUF
		}
		n := copy(p[done:], buf[BUF - left:])
		done += n
		left -= n
	}
	pad := -len(p) & 7
	assert(pad <= left, "rng: a read's padding crosses a refill")
	left -= pad
}
