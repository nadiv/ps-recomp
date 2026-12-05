// A native build loads a FLAT build's state file (core state_file.odin,
// state_cross_check and state_cross_resume): the machine is one, and only
// the host frames differ. Under FLAT those are data (kernel.Flat_Ctx, the
// IPU's and the IOP's flat runs); here each becomes the coroutine it stands
// for (kernel cross.odin). A state this build cannot go on from is refused,
// and the console runs on from the state before the load.
package ps2

@(require) import "core:fmt" // these used only when !FLAT

import "ps:core"
@(require) import iop "iop"
@(require) import ipu "ipu"
@(require) import kernel "kernel"

when !core.FLAT {
	@(private = "file")
	cross_check :: proc() -> string {
		// The IPU's command runs on a coroutine here, its flat run there
		// (ipu.Ipu_Flat): one taken mid-command is the FLAT build's.
		if ipu.ipu_cross_busy() {return "taken mid-movie; load it in the FLAT build"}
		if why, id := kernel.cross_refuse(FLAT_MOD_MARK); why != "" {
			return fmt.tprintf("%s (thread %d); load it in the FLAT build", why, id)
		}
		if why, id := iop.th_cross_refuse(); why != "" {
			return fmt.tprintf("%s (IOP thread %d); load it in the FLAT build", why, id)
		}
		return ""
	}

	@(private)
	cross_init :: proc() {
		core.state_cross_check = cross_check
		core.state_cross_resume = proc() -> ^core.Coroutine {
			iop.th_cross_resume()
			return kernel.cross_resume()
		}
		kernel.cross_chain = interp_cross
	}
}
