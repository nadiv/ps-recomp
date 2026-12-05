// The on-screen pad's picture: smooth shapes made here at the screen's own
// pixels, from the layout the touches are tested against (pad_layout), so
// what shows is what answers. Built once per screen size.
//
// The pad lies on the whole screen, over the picture and beside it, so the
// renderer's logical canvas is dropped while it is drawn: the pad does not
// move or resize with the picture or the Detail setting.
#+build linux:android
package psx_host

import "core:math"
import "core:math/linalg"
import "ps:core"
import sdl "vendor:sdl2"

@(private)
Pad_Sprite :: struct {
	tex:  ^sdl.Texture,
	rect: sdl.Rect,
}

@(private)
pad_art: struct {
	w, h: i32,
	dpad: Pad_Sprite,
	// The light on a held arm: up, right, down, left (PAD_ARMS).
	arms: [4]Pad_Sprite,
	// The face buttons then the bars (Pad_Layout), at rest and held.
	keys: [10][2]Pad_Sprite,
	// The ring a tap on the picture leaves.
	mark: Pad_Sprite,
}

// Real time a tap's ring takes to fade out.
@(private)
TAP_MARK_MS :: 350

@(private)
PAD_ARMS := [4]struct {
	bit: u16,
	dir: [2]f32,
}{{PAD_UP, {0, -1}}, {PAD_RIGHT, {1, 0}}, {PAD_DOWN, {0, 1}}, {PAD_LEFT, {-1, 0}}}

@(private)
PAD_LABELS := [6]string{"L2", "L1", "R2", "R1", "SELECT", "START"}

// Colours, as red, green, blue, opacity.
@(private)
PAD_BASE :: [4]f32{0.08, 0.09, 0.13, 0.45}
@(private)
PAD_BASE_HELD :: [4]f32{0.45, 0.50, 0.65, 0.72}
@(private)
PAD_RIM :: [4]f32{1, 1, 1, 0.5}
@(private)
PAD_RIM_HELD :: [4]f32{1, 1, 1, 0.95}
@(private)
PAD_INK :: [4]f32{1, 1, 1, 0.85}
// Triangle, circle, cross, square: the face buttons' own colours.
@(private)
PAD_SYMBOL := [4][4]f32 {
	{0.27, 0.82, 0.67, 0.95},
	{0.92, 0.39, 0.39, 0.95},
	{0.49, 0.70, 0.91, 0.95},
	{0.84, 0.59, 0.84, 0.95},
}

// A picture being painted: colours multiplied by their opacity.
@(private)
Pad_Canvas :: struct {
	pix:  [][4]f32,
	w, h: int,
}

// A box with round corners (a circle, when `round` is its half size).
@(private)
Pad_Box :: struct {
	c, half: [2]f32,
	round:   f32,
}

// Up to three line segments, `r` thick to each side.
@(private)
Pad_Lines :: struct {
	seg: [3][2][2]f32,
	n:   int,
	r:   f32,
}

// The d-pad's cross, or only the part of it inside `clip`.
@(private)
Pad_Plus :: struct {
	across, down: Pad_Box,
	clip:         Maybe(Pad_Box),
}

@(private)
Pad_Shape :: union {
	Pad_Box,
	Pad_Lines,
	Pad_Plus,
}

@(private)
box_distance :: proc(b: Pad_Box, p: [2]f32) -> f32 {
	q := linalg.abs(p - b.c) - b.half + b.round
	return linalg.length(linalg.max(q, [2]f32{})) + min(max(q.x, q.y), 0) - b.round
}

// How far p is outside a shape's edge; negative inside.
@(private)
shape_distance :: proc(s: Pad_Shape, p: [2]f32) -> f32 {
	switch v in s {
	case Pad_Box:
		return box_distance(v, p)
	case Pad_Lines:
		d := max(f32)
		for i in 0 ..< v.n {
			a, ab := v.seg[i][0], v.seg[i][1] - v.seg[i][0]
			t := clamp(linalg.dot(p - a, ab) / linalg.dot(ab, ab), 0, 1)
			d = min(d, linalg.length(p - a - ab * t))
		}
		return d - v.r
	case Pad_Plus:
		d := min(box_distance(v.across, p), box_distance(v.down, p))
		if clip, ok := v.clip.?; ok {
			d = max(d, box_distance(clip, p))
		}
		return d
	}
	return max(f32)
}

