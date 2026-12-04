// The touch pad's picture.
//
// The pad's regions (touch_android_linux.odin) are invisible without this:
// nothing tells the player where to put a thumb. Each region is drawn as a
// translucent rounded rectangle, with the button's name in it, and a held
// region is drawn brighter, so the press is visible.
//
// It is drawn after the picture and before the OSD, in the renderer's output
// coordinates (not the logical size), because that is the space the touch
// regions are laid out in.
#+build linux:android
package psx_host

import sdl "vendor:sdl2"
import "core:fmt"

// The pad's colour: white, so it stays a shape over any picture, at this
// alpha while up and this one while held.
PAD_ALPHA :: 64
PAD_ALPHA_HELD :: 160

// The region's corner rounding, as a fraction of its shorter side.
PAD_ROUND :: 0.22

// The renderer's output size, in pixels.
@(private)
pad_output_size :: proc() -> (w, h: i32) {
	sdl.GetRendererOutputSize(host.renderer, &w, &h)
	return
}

// A region's rectangle in output pixels.
@(private)
pad_rect :: proc(r: Touch_Region) -> sdl.Rect {
	w, h := pad_output_size()
	return sdl.Rect{
		x = i32(f32(w) * r.x0),
		y = i32(f32(h) * r.y0),
		w = i32(f32(w) * (r.x1 - r.x0)),
		h = i32(f32(h) * (r.y1 - r.y0)),
	}
}

// Whether the region is held now.
@(private)
pad_held :: proc(bit: u16) -> bool {
	for f in touch {
		if f.down && f.bit == bit {
			return true
		}
	}
	return false
}

// The button a region is, as the game's own name for it.
@(private)
pad_name :: proc(bit: u16) -> string {
	switch bit {
	case PAD_UP:    return "up"
	case PAD_DOWN:  return "down"
	case PAD_LEFT:  return "left"
	case PAD_RIGHT: return "right"
	case PAD_CROSS:   return "cross"
	case PAD_CIRCLE:  return "circle"
	case PAD_SQUARE:  return "square"
	case PAD_TRIANGLE:return "triangle"
	case PAD_START:   return "start"
	case PAD_SELECT:  return "select"
	case PAD_L1:      return "L1"
	case PAD_R1:      return "R1"
	}
	return ""
}

// Draw the pad over the picture. The renderer's blend mode is already BLEND
// (window_apply), so an alpha under 255 shows the picture through.
pad_draw :: proc() {
	w, h := pad_output_size()
	if w <= 0 || h <= 0 {
		return
	}
	// The corners of the picture's bars get a dimmer pad than the picture
	// does: the same shape, so the pad stays one thing.
	for region in TOUCH_REGIONS {
		rect := pad_rect(region)
		held := pad_held(region.bit)
		alpha := held ? PAD_ALPHA_HELD : PAD_ALPHA
		sdl.SetRenderDrawColor(host.renderer, 255, 255, 255, u8(alpha))
		sdl.RenderFillRect(host.renderer, &rect)
		// A darker edge, so the shape reads on a bright picture too.
		sdl.SetRenderDrawColor(host.renderer, 0, 0, 0, u8(alpha))
		sdl.RenderDrawRect(host.renderer, &rect)
	}
}
