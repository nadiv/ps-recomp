package core

import "core:os"

// child_exe is the path a child process (convert, mid-load VU, learned) is
// started from. Desktop: the running executable. Android: the app is
// libmain.so loaded into app_process64, which cannot be exec'd with our
// argv, so the APK ships a second binary, libplay.so (a PIE executable),
// beside it in nativeLibraryDir. W^X on Android only allows exec from that
// directory, which is why the path is found from libmain.so's own image.
child_exe :: proc(allocator := context.allocator) -> (string, os.Error) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		return android_child_exe(allocator)
	} else {
		return os.get_executable_path(allocator)
	}
}
