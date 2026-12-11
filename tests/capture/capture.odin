// os.process_exec without its pipe race: run a child to its end and return
// what it wrote to stdout and stderr.
//
// os.process_exec polls its two pipes with a zero timeout and ends a stream
// on the first poll that reports a hang-up without input. Under load Linux
// can report that (HUP alone) while the child's last writes still sit in
// the pipe: the next poll gives IN|HUP. The child's closing lines (a fatal
// message, a status line) were then lost, and the busy poll burned a CPU
// while the child ran. Here the child writes to two temporary files in the
// temp directory ($TMPDIR, one per job under tests/run.py), read back after
// it has exited.
//
//	state, out, errs, err := capture.exec({command = {self, "child"}}, context.temp_allocator)
//
// start and finish split exec, to run children at once:
//
//	r := capture.start({command = {self, "a"}}) or_return
//	state, out, errs, err := capture.finish(&r, context.temp_allocator)
package capture

import "base:runtime"
import "core:os"
import "core:strings"

// A started child and the files that take its output.
Run :: struct {
	process: os.Process,
	files:   [2]^os.File, // stdout, stderr
	names:   [2]string, // the files' paths, owned here
}

// Run desc's command to its end, its stdout and stderr captured; the same
// results as os.process_exec. desc.stdout and desc.stderr must be nil.
@(require_results)
exec :: proc(desc: os.Process_Desc, allocator: runtime.Allocator) -> (state: os.Process_State, stdout, stderr: []byte, err: os.Error) {
	r := start(desc) or_return
	return finish(&r, allocator)
}

// Start desc's command with its stdout and stderr going to temporary
// files. desc.stdout and desc.stderr must be nil. Each started Run must
// reach finish, which removes the files.
@(require_results)
start :: proc(desc: os.Process_Desc) -> (r: Run, err: os.Error) {
	assert(desc.stdout == nil && desc.stderr == nil, "capture captures stdout and stderr itself")
	defer if err != nil {close_files(&r)}
	for pattern, i in ([2]string{"capture-out-*", "capture-err-*"}) {
		r.files[i] = os.create_temp_file("", pattern) or_return
		// The path outlives the handle, which owns os.name's string. On the
		// heap, not context.allocator: a test may point that at a small arena
		// of its own (state_flat, the snapshot heap).
		r.names[i] = strings.clone(os.name(r.files[i]), runtime.heap_allocator())
	}
	d := desc
	d.stdout = r.files[0]
	d.stderr = r.files[1]
	r.process = os.process_start(d) or_return
	return
}

// Wait for a started child to end, then return what it wrote and remove
// its files.
@(require_results)
finish :: proc(r: ^Run, allocator: runtime.Allocator) -> (state: os.Process_State, stdout, stderr: []byte, err: os.Error) {
	defer close_files(r)
	state = os.process_wait(r.process) or_return
	// Read through a fresh open: the child's writes moved the offset the
	// handles share with it.
	stdout = os.read_entire_file(r.names[0], allocator) or_return
	stderr = os.read_entire_file(r.names[1], allocator) or_return
	return
}

@(private)
close_files :: proc(r: ^Run) {
	for i in 0 ..< 2 {
		if r.files[i] != nil {
			os.close(r.files[i])
			os.remove(r.names[i])
			delete(r.names[i], runtime.heap_allocator())
		}
		r.files[i] = nil
		r.names[i] = ""
	}
}
