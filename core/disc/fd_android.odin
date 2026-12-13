#+build linux:android
package disc

import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"

// A document the Android app's activity opened (a disc picked through the
// system picker, android/src/org/psrecomp/play/PlayActivity.java) is named
// by its descriptor: FD_PREFIX and the number, which a child the app starts
// inherits at that number. The provider's file may not be openable again by
// that name (a provider's own storage is not the app's), so the descriptor
// itself is read, by a duplicate each open, whose close leaves the
// activity's own open for the next.
FD_PREFIX :: "/proc/self/fd/"

// The duplicate of the descriptor path names, when it has FD_PREFIX: is_fd
// false for any other path. The descriptor itself is left open across exec,
// for a child this process starts with the name on its command line: the
// activity's ParcelFileDescriptor opens it close-on-exec.
@(private)
fd_open :: proc(path: string) -> (f: ^os.File, is_fd: bool, err: os.Error) {
	if !strings.has_prefix(path, FD_PREFIX) {
		return nil, false, nil
	}
	n, ok := strconv.parse_int(path[len(FD_PREFIX):], 10)
	if !ok || n < 0 || n > int(max(i32)) {
		return nil, true, os.General_Error.Invalid_File
	}
	if errno := linux.fcntl(linux.Fd(n), linux.F_SETFD, linux.Fd(0)); errno != .NONE {
		return nil, true, os.Platform_Error(errno)
	}
	fd, errno := linux.fcntl(linux.Fd(n), linux.F_DUPFD_CLOEXEC, linux.Fd(0))
	if errno != .NONE {
		return nil, true, os.Platform_Error(errno)
	}
	return os.new_file(uintptr(fd), path), true, nil
}
