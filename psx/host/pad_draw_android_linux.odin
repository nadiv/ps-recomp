// The touch pad's controller art. Each PNG-derived BMP is an authored,
// transparent texture, not lines drawn at runtime: the renderer draws one
// pixel wide lines, and a pad made of them looks nothing like a controller.
//
// The artwork and the touch regions share one screen-normalized layout, so
// pressing a visible button activates that exact button.
#+build linux:android
package psx_host

import sdl "vendor:sdl2"
import "core:fmt"

@(private)
pad_art: map[cstring]^sdl.Texture

@(private)
PAD_ART_NAMES := [?]cstring {
	"cross", "circle", "square", "triangle",
	"dpad_up", "dpad_down", "dpad_left", "dpad_right",
	"start", "select", "l1", "r1",
}

// Load the controller art unpacked by MainActivity into its external files
// directory. The path is relative: the native side has changed into that
// directory (the entry point's chdir).
pad_art_init :: proc() -> bool {
	for name in PAD_ART_NAMES {
		path := fmt.tprintf("controller/%s.bmp", name)
		surface := sdl.LoadBMP(cstring(raw_data(path)))
		if surface == nil {
			fmt.eprintln("controller art missing:", path, sdl.GetError())
			return false
		}
		texture := sdl.CreateTextureFromSurface(host.renderer, surface)
		sdl.FreeSurface(surface)
		if texture == nil {
			fmt.eprintln("controller texture:", path, sdl.GetError())
			return false
		}
		if sdl.SetTextureBlendMode(texture, .BLEND) != 0 {
			fmt.eprintln("controller blend:", path, sdl.GetError())
			return false
		}
		pad_art[name] = texture
	}
	return true
}

// Release the textures while the renderer is still alive.
pad_art_destroy :: proc() {
	for _, texture in pad_art {
		if texture != nil {
			sdl.DestroyTexture(texture)
		}
	}
	delete(pad_art)
}

// The renderer's output size, in pixels.
@(private)
pad_output_size :: proc() -> (w, h: i32) {
	sdl.GetRendererOutputSize(host.renderer, &w, &h)
	return
}

// Whether this region is held now.
@(private)
pad_held :: proc(bit: u16) -> bool {
	for f in touch {
		if f.down && f.bit == bit {
			return true
		}
	}
	return false
}

// Draw the transparent controller art over the game picture. The logical
// canvas is dropped just for this draw, because both the touch coordinates
// and the art's layout use the whole output surface in normalized
// coordinates.
pad_draw :: proc() {
	w, h := pad_output_size()
	if w <= 0 || h <= 0 {
		return
	}
	lw, lh: i32
	sdl.RenderGetLogicalSize(host.renderer, &lw, &lh)
	if lw != 0 || lh != 0 {
		sdl.RenderSetLogicalSize(host.renderer, 0, 0)
		defer sdl.RenderSetLogicalSize(host.renderer, lw, lh)
	}
	for region in TOUCH_REGIONS {
		texture := pad_art[region.art]
		if texture == nil {
			continue
		}
		dest := sdl.Rect{
			x = i32(f32(w) * region.x0),
			y = i32(f32(h) * region.y0),
			w = i32(f32(w) * (region.x1 - region.x0)),
			h = i32(f32(h) * (region.y1 - region.y0)),
		}
		sdl.SetTextureAlphaMod(texture, u8(pad_held(region.bit) ? 255 : 225))
		sdl.RenderCopy(host.renderer, texture, nil, &dest)
	}
}
