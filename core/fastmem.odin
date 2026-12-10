// Fastmem: on Linux x86-64, EE native code loads from guest memory with no
// test of the address. The 4 GiB guest address space is one reserved
// window (fastmem_map): RAM at its base and the scratchpad at its own
// address are mapped, the rest is not, so a load of anything else (a
// register, a mirror, the BIOS) faults. The fault handler
// (fastmem_linux.odin) finds the load in its blob's site table, the
// Native_Fault the recompiler wrote for it, and sends it to the same slow
// routine the checked form's cold path calls, so the guest sees what it
// did. The first fault at a site also patches it into a jump to a thunk
// that tests the address the checked way, so a site that keeps reaching
// registers faults once per run, not once per load.
package core

// Whether this build's EE native code takes the fastmem form.
FASTMEM :: ODIN_OS == .Linux && ODIN_ARCH == .amd64

// A load of fastmem code that may fault, as code offsets: the load at
// site, the slow routine the checked form calls at slow, and done, the
// code after the load's sequence, site + done.
Native_Fault :: struct #packed {
	site, slow: u32,
	done:       u8,
}

// Loads that faulted, and the sites patched among them (thunks made), since
// the process started.
fastmem_faults, fastmem_patched: u64
