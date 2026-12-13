#+build linux:android
package core

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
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

// android_band_workers is the software GS's default band worker count on
// Android: the big cores (those faster than the slowest cluster) less the
// one the game's own thread takes, at least 1. Bands split a frame evenly,
// so a frame waits on its slowest worker: a band on a little core would
// hold up every frame. A Pixel 9 (1 X4, 3 A720, 4 A520) draws on its 3
// A720s, the game on the X4. 4 when the kernel shows no clocks (an
// emulator) or every core has the same one.
android_band_workers :: proc() -> int {
	MAX_CPUS :: 64
	freqs: [MAX_CPUS]int
	n := 0
	for i in 0 ..< MAX_CPUS {
		path := fmt.tprintf("/sys/devices/system/cpu/cpu%d/cpufreq/cpuinfo_max_freq", i)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil {break}
		freqs[n] = strconv.parse_int(strings.trim_space(string(data))) or_else 0
		n += 1
	}
	if n == 0 {return 4}
	lo, big := freqs[0], 0
	for f in freqs[:n] {lo = min(lo, f)}
	for f in freqs[:n] {
		if f > lo {big += 1}
	}
	if big == 0 {return 4}
	return max(big - 1, 1)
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
