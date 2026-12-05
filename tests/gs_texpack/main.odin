// The texture pack's trust boundary and alpha (ps2/gs/texpack.odin): every
// PS2 alpha 0..0x80 survives a dump's encode and a pack's decode; file names
// parse only as the pack names files, with a texture format, a power-of-2
// size up to 1024 and a patch inside its texture; anything else is refused.
package main

import "core:fmt"
import "core:os"
import "ps:ps2/gs"

@(private = "file")
failed := 0

@(private = "file")
fail :: proc(msg: string, args: ..any) {
	fmt.eprintfln(msg, ..args)
	failed += 1
}

main :: proc() {
	for a in u32(0) ..= 0x80 {
		if b := gs.tex_pack_alpha_in(gs.tex_pack_alpha_out(a)); b != a {fail("FAIL alpha %#x comes back %#x", a, b)}
	}
	// Every 8-bit alpha decodes inside the PS2's range.
	for a8 in u32(0) ..= 255 {
		if b := gs.tex_pack_alpha_in(a8); b > 0x80 {fail("FAIL alpha8 %d decodes to %#x", a8, b)}
	}

	f, ok := gs.tex_pack_parse("0123456789abcdef-fedcba9876543210-13-256x128.png")
	if !ok || f.image != 0x0123456789abcdef || f.clut != 0xfedcba9876543210 || f.psm != 0x13 || f.w != 256 || f.h != 128 || f.patch || f.rect != {0, 0, 256, 128} {
		fail("FAIL full name parsed %v %v", ok, f)
	}
	f, ok = gs.tex_pack_parse("0123456789abcdef-0-00-64x64.png")
	if !ok || f.clut != 0 || f.psm != 0 {fail("FAIL direct-colour name parsed %v %v", ok, f)}
	f, ok = gs.tex_pack_parse("0123456789abcdef-0-14-64x32@8,4,16x16.png")
	if !ok || !f.patch || f.rect != {8, 4, 16, 16} || f.w != 64 || f.h != 32 {fail("FAIL patch name parsed %v %v", ok, f)}
	f, ok = gs.tex_pack_parse("0123456789abcdef-0-14-64x32@48,16,16x16.png")
	if !ok || f.rect != {48, 16, 16, 16} {fail("FAIL patch at the corner parsed %v %v", ok, f)}

	bad := []string {
		"0123456789abcdef-0-13-256x128.PNG", // suffix
		"0123456789abcdef-0-13-256x128", // no suffix
		"0123456789abcdef-0-13-256x128.png.png",
		"0123456789abcdef0-0-13-256x128.png", // 17 hex digits
		"-0-13-256x128.png", // empty hash
		"0123456789abcdeg-0-13-256x128.png", // not hex
		"0123456789abcdef-0-03-256x128.png", // not a texture format
		"0123456789abcdef-0-30-256x128.png",
		"0123456789abcdef-0-013-256x128.png", // psm 3 digits
		"0123456789abcdef-0-3-256x128.png", // psm 1 digit
		"0123456789abcdef-0-13-2048x128.png", // over 1024
		"0123456789abcdef-0-13-0x128.png", // empty
		"0123456789abcdef-0-13-100x128.png", // not a power of 2
		"0123456789abcdef-0-13-256x128x2.png",
		"0123456789abcdef-0-13-256.png",
		"0123456789abcdef-0-13-x128.png",
		"0123456789abcdef-0-13-256x-128.png",
		"0123456789abcdef-0-13-999999999999x128.png", // digits overflow
		"0123456789abcdef-0-14-64x32@60,0,8x8.png", // patch past the right edge
		"0123456789abcdef-0-14-64x32@0,30,8x8.png", // past the bottom
		"0123456789abcdef-0-14-64x32@0,0,0x8.png", // empty patch
		"0123456789abcdef-0-14-64x32@0,0,8x0.png",
		"0123456789abcdef-0-14-64x32@0,0.png", // patch missing its size
		"0123456789abcdef-0-14-64x32@0,0,8.png",
		"0123456789abcdef-0-14-64x32@a,0,8x8.png",
		"0123456789abcdef-0-14-64x32@65535,65535,2x2.png",
		"0123456789abcdef-0-14.png",
		"",
		".png",
	}
	for name in bad {
		if f, ok = gs.tex_pack_parse(name); ok {fail("FAIL %q parsed: %v", name, f)}
	}

	fmt.println(failed == 0 ? "PASS gs_texpack" : "FAIL gs_texpack")
	os.exit(failed == 0 ? 0 : 1)
}
