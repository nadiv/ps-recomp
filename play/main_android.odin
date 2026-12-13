#+build linux:android
// The Android entry. The app is libmain.so, which SDL's Java activity
// loads and calls SDL_main in, on its own thread: Odin calls no main in a
// shared library. A child (convert, mid-load VU, learned) is libplay.so,
// the same code built as an executable (core.child_exe), which enters at
// main as on Linux.
package play

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sys/android"
import "core:thread"
import "ps:core"
import sdl "vendor:sdl2"

// The disc the launcher picked, played once its window is gone
// (launcher_window.odin); "" when it quit instead.
android_disc: string

// The message (SDL_AndroidSendMessage) that has the activity open the
// system picker: SDLActivity's first user command, PlayActivity.PICK.
ANDROID_PICK :: 0x8000

// The message that has the activity drop the documents library.tsv no
// longer names (PlayActivity.FORGET): param 1 after the player removed a
// disc, so a copy is deleted only once the player says so; 0 after an add
// replaced a row, its copy deleted at once.
ANDROID_FORGET :: 0x8001

@(export)
SDL_main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
	context = runtime.default_context()
	// An app's stdout and stderr are /dev/null; a child's inherit these.
	// A failure has nowhere to be printed.
	_ = android.redirect_stdio_to_logcat("ps-recomp")
	if !stderr_tail_init() {
		fmt.eprintln("android: stderr keeps no lines for a failed game's dialog")
	}
	// What the GPU offers a renderer, for the log of a phone's run.
	core.vk_facts()
	// The app's own storage. Set before anything runs, so a child gets it
	// from the environment and never asks SDL, which needs Java.
	files := sdl.AndroidGetInternalStoragePath()
	if files == nil {
		fmt.eprintln("android: no internal storage path:", sdl.GetError())
	}
	if core.env("DATA") == "" && files != nil {
		_ = os.set_env(core.env_name("DATA"), string(files))
	}
	// Android has no /tmp and gives an app no TMPDIR: temporary files (the
	// mid-run compile's) go in the app's cache directory, beside files/.
	// Set here, not by the activity: under a native bridge the translated
	// libc has an environment of its own, which Java's Os.setenv misses.
	if os.get_env("TMPDIR", context.temp_allocator) == "" && files != nil {
		_ = os.set_env("TMPDIR", fmt.tprintf("%s/cache", os.dir(string(files))))
	}
	// Netplay is off (ps2/host/net.odin): its rollback is untested here, and
	// tracks 4K pages, so a 16K-page kernel refuses it (core rb_start).
	fmt.eprintfln("android: netplay is off (untested on Android); rollback needs 4K pages, this kernel has %d", core.android_page_size())
	args := make([]string, max(int(argc), 1))
	args[0] = "libmain.so"
	for i in 1 ..< int(argc) {
		args[i] = string(argv[i])
	}
	// The library, or the game the activity was started on (its disc
	// extra), then the game picked in the library. A console's quit and
	// fatal paths end the process (core.exit) rather than return here: the
	// dialog comes from there too.
	core.exit_hook = game_failed
	status := run(args)
	if status == 0 && android_disc != "" {
		status = run({args[0], android_disc})
	}
	core.exit_hook = nil
	if status != 0 {game_failed("")}
	return i32(status)
}

// Show why the game stopped (reason, else stderr's last lines) in a dialog, which waits
// for the player, before the process ends and the activity closes. Called
// from any thread and stack (core.exit's caller): the box goes up from a
// thread of its own, as SDL's call into Java aborts the app from a
// coroutine's stack. SDL attaches that thread to Java, and the activity
// shows the box on its UI thread.
@(private = "file")
game_failed :: proc(reason: string) {
	text := fmt.ctprintf("The game stopped with an error:\n\n%s", reason if reason != "" else stderr_tail())
	t := thread.create_and_start_with_poly_data(text, game_failed_box)
	if t == nil {
		fmt.eprintln("android: no thread for the failed game's dialog")
		return
	}
	thread.join(t)
	thread.destroy(t)
}

@(private = "file")
game_failed_box :: proc(text: cstring) {
	if sdl.ShowSimpleMessageBox({.ERROR}, "ps-recomp", text, nil) != 0 {
		fmt.eprintln("android: SDL_ShowSimpleMessageBox:", sdl.GetError())
	}
}

// The child's entry: libplay.so (android/child.c) is an executable that
// links this library and calls here with its argv, so a child runs the
// same code as the app without Java (it is given PS_DATA, and no window).
@(export)
ps_child_main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
	context = runtime.default_context()
	args := make([]string, max(int(argc), 1))
	args[0] = core.ANDROID_CHILD_EXE
	for i in 1 ..< int(argc) {
		args[i] = string(argv[i])
	}
	return i32(run(args))
}
