#+build !linux
// Starting and waiting for a child of this executable outside Linux
// (child_linux.odin).
package play

import "core:os"
import "core:time"

// Start command with its stdout and stderr out and its stdin /dev/null.
@(private)
child_start :: proc(command: []string, out: ^os.File) -> (os.Process, os.Error) {
	return os.process_start({command = command, stdout = out, stderr = out})
}

// os.process_wait(p, timeout).
@(private)
child_wait :: proc(p: os.Process, timeout: time.Duration) -> (os.Process_State, os.Error) {
	return os.process_wait(p, timeout)
}
