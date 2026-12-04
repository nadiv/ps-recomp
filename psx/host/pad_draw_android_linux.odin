// The touch pad's picture.
//
// The pad's regions (touch_android_linux.odin) are invisible without this:
// nothing tells the player where to put a thumb. Each region draws its
// button the way a PlayStation pad shows it: a cross and the three shapes on
// the right, arrows on the d-pad, over a faint disc. A held button brightens
// so the press is visible.
//
// It is drawn in the renderer's output pixels, the same space the touch
// regions are laid out in (the logical canvas is dropped while drawing, so a
// shape lands exactly on its own hit area).
#+build linux:android
package psx_host

import sdl "vendor:sdl2"
import "core:math"

PAD_ALPHA :: 150
PAD_ALPHA_HELD :: 255
PAD_DISC_ALPHA :: 48
PAD_DISC_ALPHA_HELD :: 110
PAD_THICK :: 0.16
PAD_RING_STEPS :: 48

@(private)
pad_output_size :: proc() -> (w, h: i32) {
	sdl.GetRendererOutputSize(host.renderer, &w, &h)
	return
}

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

@(private)
pad_held :: proc(bit: u16) -> bool {
	for f in touch {
		if f.down && f.bit == bit {
			return true
		}
	}
	return false
}

@(private)
pad_disc :: proc(cx, cy, r: f32) {
	y := -r
	for y <= r {
		half := math.sqrt(max(r * r - y * y, 0))
		sdl.RenderDrawLineF(host.renderer, cx - half, cy + y, cx + half, cy + y)
		y += 2
	}
}

@(private)
pad_line :: proc(x0, y0, x1, y1, thick: f32) {
	dx := x1 - x0
	dy := y1 - y0
	len := math.sqrt(dx * dx + dy * dy)
	if len == 0 {
		return
	}
	nx, ny := -dy / len, dx / len
	half := thick / 2
	n := max(i32(thick), 1)
	for i in i32(0) ..< n {
		t := f32(i)/f32(max(n - 1, 1)) - 0.5
		ox, oy := nx * half * 2 * t, ny * half * 2 * t
		sdl.RenderDrawLineF(host.renderer, x0 + ox, y0 + oy, x1 + ox, y1 + oy)
	}
}

@(private)
pad_ring :: proc(cx, cy, r, thick: f32) {
	inner := r - thick
	for i in 1 ..= PAD_RING_STEPS {
		a0 := f32(i - 1) / PAD_RING_STEPS * math.TAU
		a1 := f32(i) / PAD_RING_STEPS * math.TAU
		sdl.RenderDrawLineF(host.renderer, cx + math.cos(a0) * r, cy + math.sin(a0) * r, cx + math.cos(a1) * r, cy + math.sin(a1) * r)
		sdl.RenderDrawLineF(host.renderer, cx + math.cos(a0) * inner, cy + math.sin(a0) * inner, cx + math.cos(a1) * inner, cy + math.sin(a1) * inner)
	}
}

@(private)
pad_cross :: proc(cx, cy, r, thick: f32) {
	d := r * 0.7071
	pad_line(cx - d, cy - d, cx + d, cy + d, thick)
	pad_line(cx - d, cy + d, cx + d, cy - d, thick)
}

@(private)
pad_square :: proc(cx, cy, r, thick: f32) {
	d := r * 0.7071
	pad_line(cx - d, cy - d, cx + d, cy - d, thick)
	pad_line(cx + d, cy - d, cx + d, cy + d, thick)
	pad_line(cx + d, cy + d, cx - d, cy + d, thick)
	pad_line(cx - d, cy + d, cx - d, cy - d, thick)
}

@(private)
pad_triangle :: proc(cx, cy, r, thick: f32) {
	tx, ty := cx, cy - r
	lx, ly := cx - r * 0.866, cy + r * 0.5
	rx, ry := cx + r * 0.866, cy + r * 0.5
	pad_line(tx, ty, lx, ly, thick)
	pad_line(lx, ly, rx, ry, thick)
	pad_line(rx, ry, tx, ty, thick)
}

@(private)
pad_arrow :: proc(cx, cy, r, thick, dx, dy: f32) {
	tx, ty := cx + dx * r, cy + dy * r
	sx, sy := dy * 0.7071 - dx * 0.7071, -dx * 0.7071 - dy * 0.7071
	pad_line(tx, ty, tx + sx * r, ty + sy * r, thick)
	pad_line(tx, ty, tx - sx * r, ty - sy * r, thick)
	pad_line(cx - dx * r * 0.6, cy - dy * r * 0.6, cx + dx * r * 0.6, cy + dy * r * 0.6, thick)
}

@(private)
pad_bar :: proc(cx, cy, w, h, thick: f32) {
	pad_line(cx - w / 2, cy - h / 2, cx + w / 2, cy - h / 2, thick)
	pad_line(cx + w / 2, cy - h / 2, cx + w / 2, cy + h / 2, thick)
	pad_line(cx + w / 2, cy + h / 2, cx - w / 2, cy + h / 2, thick)
	pad_line(cx - w / 2, cy + h / 2, cx - w / 2, cy - h / 2, thick)
}

@(private)
pad_shape :: proc(bit: u16, cx, cy, r, thick: f32) {
	switch bit {
	case PAD_CROSS:     pad_cross(cx, cy, r, thick)
	case PAD_CIRCLE:    pad_ring(cx, cy, r, thick)
	case PAD_SQUARE:    pad_square(cx, cy, r, thick)
	case PAD_TRIANGLE:  pad_triangle(cx, cy, r, thick)
	case PAD_UP:        pad_arrow(cx, cy, r, thick, 0, -1)
	case PAD_DOWN:      pad_arrow(cx, cy, r, thick, 0, 1)
	case PAD_LEFT:      pad_arrow(cx, cy, r, thick, -1, 0)
	case PAD_RIGHT:     pad_arrow(cx, cy, r, thick, 1, 0)
	case PAD_L1, PAD_R1: pad_bar(cx, cy, r * 1.8, r * 0.7, thick)
	case PAD_START, PAD_SELECT:
		pad_disc(cx, cy, r * 0.45)
	}
}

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
	sdl.SetRenderDrawBlendMode(host.renderer, .BLEND)
	for region in TOUCH_REGIONS {
		rect := pad_rect(region)
		held := pad_held(region.bit)
		cx, cy := f32(rect.x) + f32(rect.w) / 2, f32(rect.y) + f32(rect.h) / 2
		r := min(f32(rect.w), f32(rect.h)) * 0.42
		thick := r * PAD_THICK
		sdl.SetRenderDrawColor(host.renderer, 0, 0, 0, u8(held ? PAD_DISC_ALPHA_HELD : PAD_DISC_ALPHA))
		pad_disc(cx, cy, r * 1.25)
		sdl.SetRenderDrawColor(host.renderer, 255, 255, 255, u8(held ? PAD_ALPHA_HELD : PAD_ALPHA))
		pad_shape(region.bit, cx, cy, r, thick)
	}
}
