#+build linux:android
package core

import "core:os"
import "core:path/filepath"
import "core:strings"

// ANDROID_CHILD_EXE is the executable the APK ships in jniLibs beside
// libmain.so; the packager installs it into nativeLibraryDir with it.
ANDROID_CHILD_EXE :: "libplay.so"

@(private = "file")
Dl_Info :: struct {
	fname: cstring,
	fbase: rawptr,
	sname: cstring,
	saddr: rawptr,
}

foreign import libdl "system:dl"
foreign import libc "system:c"

// AT_PAGESZ: the kernel's page size in the auxiliary vector (the same on
// bionic and glibc, unlike the _SC_PAGESIZE number).
@(private = "file")
AT_PAGESZ :: 6

@(private = "file", default_calling_convention = "c")
foreign libc {
	getauxval :: proc(type: uint) -> uint ---
}

// android_page_size is the page size the kernel runs with: 4096, or 16384
// on the 16K-page devices Android 15 allows.
android_page_size :: proc() -> uint {
	return getauxval(AT_PAGESZ)
}

@(private = "file", default_calling_convention = "c")
foreign libdl {
	dladdr :: proc(addr: rawptr, info: ^Dl_Info) -> i32 ---
}

// self_image is the path of the shared object this code was loaded from
// (libmain.so in the app, libplay.so in a child), or "" when dladdr fails.
self_image :: proc(allocator := context.allocator) -> string {
	info: Dl_Info
	if dladdr(rawptr(self_image), &info) == 0 || info.fname == nil {
		return ""
	}
	return strings.clone_from_cstring(info.fname, allocator)
}

android_child_exe :: proc(allocator := context.allocator) -> (string, os.Error) {
	lib := self_image(context.temp_allocator)
	if lib == "" {
		return "", os.General_Error.Not_Exist
	}
	path, err := filepath.join({filepath.dir(lib), ANDROID_CHILD_EXE}, allocator)
	if err != nil {
		return "", err
	}
	return path, nil
}
