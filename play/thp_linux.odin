#+build linux
package play

import "core:sys/linux"

// prctl's PR_SET_THP_DISABLE and its PR_THP_DISABLE_EXCEPT_ADVISED flag
// (linux/prctl.h), which goes in the third argument: in the second the
// kernel takes it as plain "disable", MADV_HUGEPAGE memory included.
@(private = "file")
PR_SET_THP_DISABLE :: 41
@(private = "file")
PR_THP_DISABLE_EXCEPT_ADVISED :: 1 << 1

// Transparent huge pages only where memory asks for them (map_code's
// code): with the system's "always", each 4 MiB temp arena of which a few
// kB are used, the heap and the bss fault in whole 2 MiB pages: 22 to 32
// MiB of peak resident memory on PS2 games, at the same cycles. Memory
// touched before init keeps the pages it got. Children (conversions)
// inherit it. A kernel without the flag refuses it, and pages stay as the
// system has them.
@(init, private = "file")
thp_advised_only :: proc "contextless" () {
	_ = linux.prctl(PR_SET_THP_DISABLE, 1, PR_THP_DISABLE_EXCEPT_ADVISED, 0, 0)
}
