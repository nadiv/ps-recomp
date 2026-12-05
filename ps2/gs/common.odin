// What the software GS shares with the GPU GS (gpu.odin), which not every
// target builds: the switch between them, local memory's page count, and
// the save state regions.
package ps2_gs

import "core:mem"
import "ps:core"

// Set by hw_init: draws, transfers and scanout go to the GPU.
hw_on: bool

// Set by tex_dump_init (texdump.odin): PS_TEXTURE_DUMP writes the textures
// draws sample.
tex_dump_on: bool

// Set by tex_pack_init (texpack.odin): PS_TEXTURE_PACK replaces the textures
// draws sample with PNGs named as the dump names them.
tex_pack_on: bool

// Either of the two: the upload, CLUT and bind hooks of texdump.odin run.
tex_hook_on: bool

@(private)
PAGES :: 512 // 8 KiB pages of local memory

@(private)
Page_Set :: [PAGES / 64]u64

// Emulated GS state outside gs, for save states (add registers a
// region): the front end's, and local memory itself when the software GS
// holds it; the GPU GS saves its copy through hw_snap_save/hw_snap_load.
snap_regions :: proc(add: Snap_Add) {
	snap_one(add, &xfer, "gs:xfer")
	snap_one(add, &clut, "gs:clut")
	snap_one(add, &cbp0, "gs:cbp0")
	snap_one(add, &cbp1, "gs:cbp1")
	snap_one(add, &cur, "gs:cur")
	snap_one(add, &queue, "gs:queue")
	snap_one(add, &nq, "gs:nq")
	if !hw_on {snap_one(add, &vram, "gs:vram")}
}

// core.snap_add_bytes's shape: bytes, name, whether plain (core.type_plain).
Snap_Add :: proc(b: []u8, name: string, plain: bool)

@(private = "file")
snap_one :: proc(add: Snap_Add, p: ^$T, name: string) {
	add(mem.ptr_to_bytes(p), name, core.type_plain(type_info_of(T)))
}
