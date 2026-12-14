package core

import "core:os"

// make_dir_all makes path and every missing parent, as os.make_directory_all.
// Android: os.make_directory_all opens each ancestor as a directory, and an
// app may search /data and /data/data but not open them (drwxrwx--x
// system), so it fails Permission_Denied on the app's own files directory.
// There each prefix is made with a plain mkdir instead; an ancestor's error
// (it exists, or it may only be searched) is left to the next mkdir, and the
// leaf's error is the result, .Exist when it was already there, as
// os.make_directory_all gives.
make_dir_all :: proc(path: string) -> os.Error {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		for i in 1 ..< len(path) {
			if path[i] == '/' && path[i - 1] != '/' {
				_ = os.make_directory(path[:i])
			}
		}
		return os.make_directory(path)
	} else {
		return os.make_directory_all(path)
	}
}
