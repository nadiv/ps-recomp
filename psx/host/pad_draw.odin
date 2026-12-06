// The touch controls' picture: smooth shapes made here at the screen's own
// pixels, from the layout the touches are tested against (pad_layout, or the
// port's), so what shows is what answers. Built once per screen size.
//
// The pad lies on the whole screen, over the picture and beside it, so the
// renderer's logical canvas is dropped while it is drawn: the pad does not
// move or resize with the picture or the Detail setting.
package psx_host

import "core:fmt"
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
	// The port's stick: its ring and its knob; the fixed pad's ring, with
	// its four arrows, and an arrow lit, up, right, down, left.
	ring, knob: Pad_Sprite,
	base:       Pad_Sprite,
	base_arms:  [4]Pad_Sprite,
	// The fixed pad's radius its pictures were made for.
	base_r:     i32,
	// The port's buttons drawn so far, kept by their looks.
	custom:   [CUSTOM_SPRITES]Custom_Sprite,
	custom_n: int,
}

@(private)
CUSTOM_SPRITES :: 96

@(private)
Custom_Look :: struct {
	label:  string,
	icon:   u8,
	glyph:  Touch_Glyph,
	hw, hh: i32,
	held:   bool,
}

@(private)
Custom_Sprite :: struct {
	look: Custom_Look,
	s:    Pad_Sprite,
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

// The soft shadow under the port's buttons; their colours are the theme's
// (touch_theme).
@(private)
BTN_SHADE :: [4]f32{0, 0, 0, 0.30}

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

@(private)
canvas_make :: proc(w, h: f32) -> (cv: Pad_Canvas, mid: [2]f32) {
	cv.w, cv.h = int(math.ceil(w)) + 2, int(math.ceil(h)) + 2
	cv.pix = make([][4]f32, cv.w * cv.h)
	return cv, {f32(cv.w), f32(cv.h)} / 2
}

@(private)
canvas_put :: proc(cv: ^Pad_Canvas, i: int, color: [4]f32, cover: f32) {
	a := color.a * cover
	src := [4]f32{color.r * a, color.g * a, color.b * a, a}
	cv.pix[i] = src + cv.pix[i] * (1 - a)
}

// Paint a shape over the canvas, its edge a pixel soft: filled, or with
// `rim` only that band inside its edge, or with `stroke` a line along it.
@(private)
canvas_paint :: proc(cv: ^Pad_Canvas, s: Pad_Shape, color: [4]f32, rim: f32 = 0, stroke: f32 = 0, low: Maybe([4]f32) = nil) {
	for y in 0 ..< cv.h {
		// A face graded from `color` at the top to `low` at the bottom.
		color := color
		if l, ok := low.?; ok {
			color = linalg.lerp(color, l, f32(y) / f32(max(cv.h - 1, 1)))
		}
		for x in 0 ..< cv.w {
			d := shape_distance(s, {f32(x) + 0.5, f32(y) + 0.5})
			if rim > 0 {
				d = max(d, -d - rim)
			}
			if stroke > 0 {
				d = abs(d) - stroke / 2
			}
			if d < 0.5 {
				canvas_put(cv, y * cv.w + x, color, min(0.5 - d, 1))
			}
		}
	}
}

// Paint `text` in the port's 8x8 font centred on `at`, capitals `height`
// pixels tall and no wider than `width`: the font's pixels, smoothed into
// round strokes.
@(private)
canvas_text :: proc(cv: ^Pad_Canvas, text: string, at: [2]f32, height, width: f32, color: [4]f32) {
	COLS :: 8 * 8
	bits: [COLS * 8]u32
	for ch, i in transmute([]u8)text {
		core.font_glyph(bits[:], COLS, ch, i * 8, 0, 1)
	}
	// The ink's own bounds: the font's cells are padded unevenly.
	lo, hi := [2]int{COLS, 8}, [2]int{}
	for v, i in bits {
		if v != 0 {
			p := [2]int{i % COLS, i / COLS}
			lo, hi = linalg.min(lo, p), linalg.max(hi, p + 1)
		}
	}
	if hi.x <= lo.x {
		return
	}
	ink := [2]f32{f32(hi.x - lo.x), f32(hi.y - lo.y)}
	scale := min(height / ink.y, width / ink.x)
	corner := at - ink * scale / 2
	lit :: proc(bits: []u32, x, y: int) -> f32 {
		return x >= 0 && y >= 0 && x < COLS && y < 8 && bits[y * COLS + x] != 0 ? 1 : 0
	}
	for y in max(int(corner.y - scale), 0) ..< min(int(corner.y + (ink.y + 1) * scale), cv.h) {
		for x in max(int(corner.x - scale), 0) ..< min(int(corner.x + (ink.x + 1) * scale), cv.w) {
			// In font pixels, from the centre of the first.
			u := (f32(x) + 0.5 - corner.x) / scale + f32(lo.x) - 0.5
			v := (f32(y) + 0.5 - corner.y) / scale + f32(lo.y) - 0.5
			i, j := int(math.floor(u)), int(math.floor(v))
			fu, fv := u - f32(i), v - f32(j)
			s := math.lerp(
				math.lerp(lit(bits[:], i, j), lit(bits[:], i + 1, j), fu),
				math.lerp(lit(bits[:], i, j + 1), lit(bits[:], i + 1, j + 1), fu),
				fv,
			)
			cover := clamp((s - 0.5) * scale + 0.5, 0, 1)
			if cover > 0 {
				canvas_put(cv, y * cv.w + x, color, cover)
			}
		}
	}
}

// The canvas as a texture to be drawn centred on (cx, cy); the canvas is
// freed.
@(private)
canvas_sprite :: proc(cv: Pad_Canvas, cx, cy: f32) -> (s: Pad_Sprite) {
	defer delete(cv.pix)
	argb := make([]u32, len(cv.pix))
	defer delete(argb)
	for v, i in cv.pix {
		if v.a <= 0 {
			continue
		}
		r, g, b := v.r / v.a, v.g / v.a, v.b / v.a
		argb[i] = u32(v.a * 255 + 0.5) << 24 | u32(r * 255 + 0.5) << 16 | u32(g * 255 + 0.5) << 8 | u32(b * 255 + 0.5)
	}
	s.rect = {i32(math.round(cx - f32(cv.w) / 2)), i32(math.round(cy - f32(cv.h) / 2)), i32(cv.w), i32(cv.h)}
	s.tex = sdl.CreateTexture(host.renderer, .ARGB8888, .STATIC, s.rect.w, s.rect.h)
	if s.tex == nil {
		pad_log("pad: texture: %v", sdl.GetError())
		return
	}
	sdl.UpdateTexture(s.tex, nil, raw_data(argb), s.rect.w * 4)
	sdl.SetTextureBlendMode(s.tex, .BLEND)
	return
}

// A face button or bar: `symbol` is the face's index, or -1 for a bar
// labelled `label`.
@(private)
key_sprite :: proc(b: Pad_Button, symbol: int, label: string, held: bool) -> Pad_Sprite {
	cv, mid := canvas_make(2 * b.hw, 2 * b.hh)
	// A face button is a circle; Select and Start are pills.
	round := symbol >= 0 || len(label) > 2 ? b.hh : 0.45 * b.hh
	shape := Pad_Box{mid, {b.hw, b.hh}, round}
	canvas_paint(&cv, shape, held ? PAD_BASE_HELD : PAD_BASE)
	canvas_paint(&cv, shape, held ? PAD_RIM_HELD : PAD_RIM, rim = max(2, 0.08 * b.hh))
	if symbol < 0 {
		height := (len(label) > 2 ? 0.72 : 0.9) * b.hh
		canvas_text(&cv, label, mid, height, 1.5 * b.hw, PAD_INK)
		return canvas_sprite(cv, b.cx, b.cy)
	}
	symbol_paint(&cv, mid, b.bit, 0.45 * b.hw, PAD_SYMBOL[symbol])
	return canvas_sprite(cv, b.cx, b.cy)
}

// A face button's symbol, `s` from its middle to its edge.
@(private)
symbol_paint :: proc(cv: ^Pad_Canvas, mid: [2]f32, bit: u16, s: f32, color: [4]f32) {
	thick := 0.29 * s
	switch bit {
	case PAD_CIRCLE:
		canvas_paint(cv, Pad_Box{mid, {s, s}, s}, color, stroke = thick)
	case PAD_SQUARE:
		canvas_paint(cv, Pad_Box{mid, {0.88 * s, 0.88 * s}, 0}, color, stroke = thick)
	case PAD_CROSS:
		d := 0.9 * s
		lines := Pad_Lines{n = 2, r = thick / 2}
		lines.seg[0] = {mid + {-d, -d}, mid + {d, d}}
		lines.seg[1] = {mid + {-d, d}, mid + {d, -d}}
		canvas_paint(cv, lines, color)
	case PAD_TRIANGLE:
		t := 1.18 * s
		// Lowered a little: a triangle centred on its corners' circle looks
		// high.
		o := mid + {0, 0.12 * t}
		top, right, left := o + {0, -t}, o + {0.866 * t, 0.5 * t}, o + {-0.866 * t, 0.5 * t}
		canvas_paint(cv, Pad_Lines{{{top, right}, {right, left}, {left, top}}, 3, thick / 2}, color)
	}
}

// The d-pad's cross, centred on `mid`, its arms reaching `r`.
@(private)
dpad_shape :: proc(mid: [2]f32, r: f32) -> Pad_Plus {
	a := 0.34 * r
	return {across = {mid, {r, a}, 0.12 * r}, down = {mid, {a, r}, 0.12 * r}}
}

// The arrow head near the end of the arm pointing `dir`.
@(private)
dpad_arrow :: proc(mid, dir: [2]f32, r: f32) -> Pad_Lines {
	side := [2]f32{-dir.y, dir.x} * 0.15 * r
	tip, base := mid + dir * 0.8 * r, mid + dir * 0.65 * r
	lines := Pad_Lines{n = 2, r = 0.028 * r}
	lines.seg[0] = {base + side, tip}
	lines.seg[1] = {tip, base - side}
	return lines
}

@(private)
pad_art_build :: proc(l: Pad_Layout) {
	pad_art_destroy()
	r := l.dr
	cv, mid := canvas_make(2 * r, 2 * r)
	canvas_paint(&cv, dpad_shape(mid, r), PAD_BASE)
	canvas_paint(&cv, dpad_shape(mid, r), PAD_RIM, rim = max(2, 0.028 * r))
	for arm in PAD_ARMS {
		canvas_paint(&cv, dpad_arrow(mid, arm.dir, r), PAD_INK)
	}
	pad_art.dpad = canvas_sprite(cv, l.dx, l.dy)
	for arm, i in PAD_ARMS {
		cv, mid = canvas_make(2 * r, 2 * r)
		a := 0.34 * r
		light := dpad_shape(mid, r)
		// The arm past the cross's middle square.
		along := (r - a) / 2
		half := arm.dir.x != 0 ? [2]f32{along, a} : [2]f32{a, along}
		light.clip = Pad_Box{mid + arm.dir * (a + along), half, 0}
		canvas_paint(&cv, light, PAD_BASE_HELD)
		canvas_paint(&cv, light, PAD_RIM_HELD, rim = max(2, 0.028 * r))
		canvas_paint(&cv, dpad_arrow(mid, arm.dir, r), PAD_RIM_HELD)
		pad_art.arms[i] = canvas_sprite(cv, l.dx, l.dy)
	}
	for held in 0 ..< 2 {
		for b, i in l.face {
			pad_art.keys[i][held] = key_sprite(b, i, "", held == 1)
		}
		for b, i in l.bars {
			pad_art.keys[len(l.face) + i][held] = key_sprite(b, -1, PAD_LABELS[i], held == 1)
		}
	}
	ring := 0.035 * min(l.w, l.h)
	cv, mid = canvas_make(2 * ring, 2 * ring)
	canvas_paint(&cv, Pad_Box{mid, {ring, ring}, ring}, PAD_INK, rim = max(2, 0.2 * ring))
	pad_art.mark = canvas_sprite(cv, mid.x, mid.y)
	t := touch_theme
	reach := STICK_REACH * min(l.w, l.h)
	cv, mid = canvas_make(2 * reach, 2 * reach)
	ring_paint(&cv, Pad_Box{mid, {reach, reach}, reach}, faint(t.body), faint(t.body_low), t.edge, t.rim)
	pad_art.ring = canvas_sprite(cv, mid.x, mid.y)
	knob := 0.45 * reach
	cv, mid = canvas_make(2 * knob, 2 * knob)
	ring_paint(&cv, Pad_Box{mid, {knob, knob}, knob}, t.held_body, t.held_body_low, t.held_edge, t.rim)
	pad_art.knob = canvas_sprite(cv, mid.x, mid.y)
	pad_art.w, pad_art.h = i32(l.w), i32(l.h)
}

@(private)
pad_art_destroy :: proc() {
	if pad_art.dpad.tex != nil {
		sdl.DestroyTexture(pad_art.dpad.tex)
	}
	if pad_art.mark.tex != nil {
		sdl.DestroyTexture(pad_art.mark.tex)
	}
	for s in pad_art.arms {
		if s.tex != nil {
			sdl.DestroyTexture(s.tex)
		}
	}
	for pair in pad_art.keys {
		for s in pair {
			if s.tex != nil {
				sdl.DestroyTexture(s.tex)
			}
		}
	}
	for s in ([]Pad_Sprite{pad_art.ring, pad_art.knob}) {
		if s.tex != nil {
			sdl.DestroyTexture(s.tex)
		}
	}
	base_forget()
	custom_forget()
	pad_art = {}
}

@(private)
custom_forget :: proc() {
	for c in pad_art.custom[:pad_art.custom_n] {
		if c.s.tex != nil {
			sdl.DestroyTexture(c.s.tex)
		}
	}
	pad_art.custom_n = 0
}

// A button of the port's: a circle with a picture over its caption, or a pill
// with a word (and a sign before it), dressed as a window's tab.
@(private)
custom_sprite :: proc(look: Custom_Look) -> Pad_Sprite {
	for c in pad_art.custom[:pad_art.custom_n] {
		if c.look == look {
			return c.s
		}
	}
	if pad_art.custom_n == CUSTOM_SPRITES {
		custom_forget()
	}
	t := touch_theme
	half := [2]f32{f32(look.hw), f32(look.hh)}
	r := min(half.x, half.y)
	drop := 0.07 * r
	cv, mid := canvas_make(2 * (half.x + drop), 2 * (half.y + drop))
	shape := Pad_Box{mid, half, r}
	canvas_paint(&cv, Pad_Box{mid + {0, drop}, half, r}, BTN_SHADE)
	pill := look.hw > look.hh
	ink := t.ink
	ring: f32
	switch {
	case look.held:
		ring = ring_paint(&cv, shape, t.held_body, t.held_body_low, t.held_edge, t.held_rim)
	case pill:
		ring = ring_paint(&cv, shape, t.tab, t.tab, t.edge, {})
		ink = t.tab_ink
	case:
		ring = ring_paint(&cv, shape, t.body, t.body_low, t.edge, t.rim)
	}
	if t.edge.a <= 0 {
		// A lone ring gets a groove inside it.
		canvas_paint(&cv, Pad_Box{mid, half - 1.8 * ring, r - 1.8 * ring}, BTN_SHADE, stroke = max(1, 0.03 * r))
	}
	switch {
	case !pill:
		round_face(&cv, look, mid, r, ink)
	case look.label == "":
		glyph_paint(&cv, look.glyph, mid, 0.5 * half.y, ink, t.body)
	case look.glyph != .None:
		// The sign at the pill's left end, the word in the rest.
		g := 0.36 * half.y
		glyph_paint(&cv, look.glyph, mid - {half.x - half.y, 0}, g, ink, t.body)
		button_text(&cv, look.label, mid + {0.5 * half.y, 0}, 0.62 * half.y, 2 * half.x - 2.6 * half.y, ink)
	case:
		button_text(&cv, look.label, mid, 0.66 * half.y, 1.6 * half.x, ink)
	}
	s := canvas_sprite(cv, mid.x, mid.y)
	pad_art.custom[pad_art.custom_n] = {look, s}
	pad_art.custom_n += 1
	return s
}

// The width of a ring's line in colour `c` on a shape of radius `r`: none
// when the theme leaves that line out.
@(private)
ring_width :: proc(c: [4]f32, r: f32) -> f32 {
	return c.a > 0 ? max(1.5, 0.06 * r) : 0
}

// A face graded from `body` to `low`, with a line round it in `edge` and a
// band just inside in `rim`; either may be left out (no opacity). The wood
// theme's one ring is its rim, at the edge. Returns how deep the rings go.
@(private)
ring_paint :: proc(cv: ^Pad_Canvas, shape: Pad_Box, body, low, edge, rim: [4]f32) -> f32 {
	r := min(shape.half.x, shape.half.y)
	canvas_paint(cv, shape, body, low = low)
	e := ring_width(edge, r)
	if e > 0 {
		canvas_paint(cv, shape, edge, rim = e)
	}
	if rim.a <= 0 {
		return e
	}
	w := e > 0 ? ring_width(rim, r) : max(2, 0.09 * r)
	canvas_paint(cv, Pad_Box{shape.c, shape.half - e, shape.round - e}, rim, rim = w)
	return e + w
}

// `c` at about half its opacity: the stick's ring lets the picture through.
@(private)
faint :: proc(c: [4]f32) -> [4]f32 {
	return {c.r, c.g, c.b, c.a * 0.55}
}

// What a round button of radius `r` shows: its picture or sign with the label
// under it, or the label alone.
@(private)
round_face :: proc(cv: ^Pad_Canvas, look: Custom_Look, mid: [2]f32, r: f32, ink: [4]f32) {
	captioned := look.label != ""
	at := captioned ? mid - {0, 0.14 * r} : mid
	drawn := canvas_icon(cv, look.icon, at, (captioned ? 0.98 : 1.15) * r)
	if !drawn && look.glyph != .None {
		glyph_paint(cv, look.glyph, at, (captioned ? 0.34 : 0.45) * r, ink, touch_theme.body)
		drawn = true
	}
	if !captioned {
		return
	}
	if drawn {
		button_text(cv, look.label, mid + {0, 0.54 * r}, 0.24 * r, 1.35 * r, ink)
	} else {
		button_text(cv, look.label, mid, 0.34 * r, 1.5 * r, ink)
	}
}

@(private)
button_text :: proc(cv: ^Pad_Canvas, text: string, at: [2]f32, height, width: f32, ink: [4]f32) {
	canvas_text(cv, text, at + {0, max(1, 0.12 * height)}, height, width, touch_theme.ink_drop)
	canvas_text(cv, text, at, height, width, ink)
}

// Under the port's pictures, whatever the theme: they are the game's own
// colours.
@(private)
ICON_DROP :: [4]f32{0, 0, 0, 0.60}

// The port's picture `id` centred on `at`, upscaled in whole steps to at most
// about `side` pixels, over its own shadow. False when there is none.
@(private)
canvas_icon :: proc(cv: ^Pad_Canvas, id: u8, at: [2]f32, side: f32) -> bool {
	if id == 0 || id >= TOUCH_ICONS || touch_icons[id].pixels == nil {
		return false
	}
	icon := touch_icons[id]
	step := max(1, int(side + 0.5) / max(icon.w, icon.h))
	size := [2]int{icon.w * step, icon.h * step}
	corner := [2]int{int(math.round(at.x)), int(math.round(at.y))} - size / 2
	for pass in 0 ..< 2 {
		off := pass == 0 ? max(1, step / 2) : 0
		for y in 0 ..< size.y {
			for x in 0 ..< size.x {
				v := icon.pixels[(y / step) * icon.w + x / step]
				a := f32(v >> 24) / 255
				px, py := corner.x + x + off, corner.y + y + off
				if a <= 0 || px < 0 || py < 0 || px >= cv.w || py >= cv.h {
					continue
				}
				color := [4]f32{f32(v >> 16 & 0xff) / 255, f32(v >> 8 & 0xff) / 255, f32(v & 0xff) / 255, 1}
				canvas_put(cv, py * cv.w + px, pass == 0 ? ICON_DROP : color, a)
			}
		}
	}
	return true
}

// The sign `glyph` in `ink`, `g` from its middle to its edge, over its shadow;
// `hole` shows through it where a sign has holes (the speech bubble's dots).
@(private)
glyph_paint :: proc(cv: ^Pad_Canvas, glyph: Touch_Glyph, at: [2]f32, g: f32, ink, hole: [4]f32) {
	d := touch_theme.ink_drop
	glyph_shapes(cv, glyph, at + {0, 0.14 * g}, g, {d.r, d.g, d.b, d.a / 2}, nil)
	glyph_shapes(cv, glyph, at, g, ink, [4]f32{hole.r, hole.g, hole.b, 1})
}

@(private)
glyph_shapes :: proc(cv: ^Pad_Canvas, glyph: Touch_Glyph, o: [2]f32, g: f32, color: [4]f32, hole: Maybe([4]f32)) {
	// Lines between points given in units of g about o.
	strokes :: proc(cv: ^Pad_Canvas, o: [2]f32, g: f32, color: [4]f32, segs: ..[2][2]f32) {
		lines := Pad_Lines{r = 0.15 * g}
		for s in segs {
			lines.seg[lines.n] = {o + s[0] * g, o + s[1] * g}
			lines.n += 1
			if lines.n == len(lines.seg) {
				canvas_paint(cv, lines, color)
				lines.n = 0
			}
		}
		if lines.n > 0 {
			canvas_paint(cv, lines, color)
		}
	}
	dot :: proc(cv: ^Pad_Canvas, c: [2]f32, r: f32, color: [4]f32) {
		canvas_paint(cv, Pad_Box{c, {r, r}, r}, color)
	}
	switch glyph {
	case .None:
	case .Up:
		strokes(cv, o, g, color, {{-1, 0.35}, {0, -0.55}}, {{0, -0.55}, {1, 0.35}})
	case .Down:
		strokes(cv, o, g, color, {{-1, -0.35}, {0, 0.55}}, {{0, 0.55}, {1, -0.35}})
	case .Left:
		strokes(cv, o, g, color, {{0.35, -1}, {-0.55, 0}}, {{-0.55, 0}, {0.35, 1}})
	case .Right:
		strokes(cv, o, g, color, {{-0.35, -1}, {0.55, 0}}, {{0.55, 0}, {-0.35, 1}})
	case .Back:
		strokes(cv, o, g, color, {{-0.95, 0}, {-0.35, -0.6}}, {{-0.95, 0}, {-0.35, 0.6}}, {{-0.95, 0}, {0.95, 0}})
	case .Check:
		strokes(cv, o, g, color, {{-0.95, 0.05}, {-0.3, 0.7}}, {{-0.3, 0.7}, {0.95, -0.6}})
	case .Close:
		strokes(cv, o, g, color, {{-0.65, -0.65}, {0.65, 0.65}}, {{-0.65, 0.65}, {0.65, -0.65}})
	case .Plus:
		strokes(cv, o, g, color, {{-0.8, 0}, {0.8, 0}}, {{0, -0.8}, {0, 0.8}})
	case .Minus:
		strokes(cv, o, g, color, {{-0.8, 0}, {0.8, 0}})
	case .Talk:
		// A speech bubble, its tail at the bottom left.
		canvas_paint(cv, Pad_Box{o + {0, -0.14 * g}, {g, 0.72 * g}, 0.45 * g}, color)
		strokes(cv, o, g, color, {{-0.35, 0.45}, {-0.68, 0.9}})
		if h, ok := hole.?; ok {
			for x in ([]f32{-0.45, 0, 0.45}) {
				dot(cv, o + {x * g, -0.14 * g}, 0.14 * g, h)
			}
		}
	case .Search:
		canvas_paint(cv, Pad_Box{o - 0.2 * g, {0.65 * g, 0.65 * g}, 0.65 * g}, color, stroke = 0.28 * g)
		strokes(cv, o, g, color, {{0.3, 0.3}, {0.85, 0.85}})
	case .Fast:
		for x in ([]f32{-0.75, 0.1}) {
			strokes(cv, o, g, color, {{x, -0.65}, {x + 0.65, 0}}, {{x + 0.65, 0}, {x, 0.65}})
		}
	case .Sort:
		strokes(cv, o, g, color, {{-0.8, -0.6}, {0.8, -0.6}}, {{-0.8, 0}, {0.3, 0}}, {{-0.8, 0.6}, {-0.15, 0.6}})
	case .Eye:
		strokes(cv, o, g, color, {{-1, 0}, {-0.45, -0.5}}, {{-0.45, -0.5}, {0.45, -0.5}}, {{0.45, -0.5}, {1, 0}})
		strokes(cv, o, g, color, {{-1, 0}, {-0.45, 0.5}}, {{-0.45, 0.5}, {0.45, 0.5}}, {{0.45, 0.5}, {1, 0}})
		dot(cv, o, 0.27 * g, color)
	}
}

// `s` drawn centred on `at`.
@(private)
pad_sprite_at :: proc(s: Pad_Sprite, at: [2]f32, opacity: f32) {
	s := s
	s.rect.x = i32(math.round(at.x - f32(s.rect.w) / 2))
	s.rect.y = i32(math.round(at.y - f32(s.rect.h) / 2))
	pad_sprite_draw(s, opacity)
}

// Draw the port's buttons and stick.
@(private)
custom_draw :: proc(l: Pad_Layout, held: u16) {
	layout := &touch_custom.layout
	for c in layout.controls[:layout.n] {
		if c.anchor == .Inset {
			continue
		}
		centre, half := control_place(l, c) or_continue
		lit := !c.dim && (c.bits != 0 && held & c.bits == c.bits || c.action != 0 && touch_holds_action(c.action))
		opacity := c.dim ? pad_opacity * touch_theme.dim : pad_opacity
		pad_sprite_at(custom_sprite({c.label, c.icon, c.glyph, i32(half.x), i32(half.y), lit}), centre, opacity)
	}
	if layout.move != .None && layout.move_fixed {
		fixed_draw(l, held)
		return
	}
	switch layout.move {
	case .None:
	case .Cross:
		cross_draw(held)
	case .Stick:
		u := min(l.w, l.h)
		for f in touch {
			if f.down && f.stick {
				lean := (f.last - f.start)
				pad_sprite_at(pad_art.ring, f.start, pad_opacity)
				pad_sprite_at(pad_art.knob, f.start + lean, pad_opacity)
				return
			}
		}
		// At rest, faint, where the thumb would find it.
		rest := [2]f32{0.27 * u, l.h - 0.27 * u}
		pad_sprite_at(pad_art.ring, rest, 0.5 * pad_opacity)
		pad_sprite_at(pad_art.knob, rest, 0.5 * pad_opacity)
	}
}

// The fixed stick or cross: one ring with its four arrows, and the arm a
// finger holds lit, or the stick's knob where it leans.
@(private)
fixed_draw :: proc(l: Pad_Layout, held: u16) {
	layout := &touch_custom.layout
	centre, r, ok := move_place(l)
	if !ok {
		return
	}
	if pad_art.base_r != i32(r) {
		base_build(r)
	}
	if layout.move_dim {
		pad_sprite_at(pad_art.base, centre, pad_opacity * touch_theme.dim)
		return
	}
	pad_sprite_at(pad_art.base, centre, pad_opacity)
	if layout.move == .Cross {
		for arm, i in PAD_ARMS {
			if held & arm.bit != 0 {
				pad_sprite_at(pad_art.base_arms[i], centre, pad_opacity)
			}
		}
		return
	}
	knob := centre
	for f in touch {
		if f.down && f.stick && f.fixed {
			knob = f.last
		}
	}
	pad_sprite_at(pad_art.knob, knob, pad_opacity)
}

// Where on the fixed pad an arm's arrow and light sit, of its radius, and
// the light's size: inside the rings round it.
@(private)
BASE_ARM_AT :: 0.64
@(private)
BASE_ARM_LIGHT :: 0.22

@(private)
base_build :: proc(r: f32) {
	base_forget()
	t := touch_theme
	glyphs := [4]Touch_Glyph{.Up, .Right, .Down, .Left}
	drop := 0.05 * r
	cv, mid := canvas_make(2 * (r + drop), 2 * (r + drop))
	canvas_paint(&cv, Pad_Box{mid + {0, drop}, {r, r}, r}, BTN_SHADE)
	ring_paint(&cv, Pad_Box{mid, {r, r}, r}, t.body, t.body_low, t.edge, t.rim)
	// The hollow the thumb rests in.
	canvas_paint(&cv, Pad_Box{mid, {0.4 * r, 0.4 * r}, 0.4 * r}, BTN_SHADE, stroke = max(1, 0.025 * r))
	for arm, i in PAD_ARMS {
		glyph_paint(&cv, glyphs[i], mid + arm.dir * BASE_ARM_AT * r, 0.14 * r, t.ink, t.body)
	}
	pad_art.base = canvas_sprite(cv, mid.x, mid.y)
	for arm, i in PAD_ARMS {
		cv, mid = canvas_make(2 * (r + drop), 2 * (r + drop))
		at := mid + arm.dir * BASE_ARM_AT * r
		light := BASE_ARM_LIGHT * r
		ring_paint(&cv, Pad_Box{at, {light, light}, light}, t.held_body, t.held_body_low, t.held_edge, {})
		glyph_paint(&cv, glyphs[i], at, 0.14 * r, t.ink, t.held_body)
		pad_art.base_arms[i] = canvas_sprite(cv, mid.x, mid.y)
	}
	pad_art.base_r = i32(r)
}

@(private)
base_forget :: proc() {
	for s in ([]Pad_Sprite{pad_art.base, pad_art.base_arms[0], pad_art.base_arms[1], pad_art.base_arms[2], pad_art.base_arms[3]}) {
		if s.tex != nil {
			sdl.DestroyTexture(s.tex)
		}
	}
	pad_art.base, pad_art.base_arms, pad_art.base_r = {}, {}, 0
}

@(private)
cross_draw :: proc(held: u16) {
	pad_sprite_draw(pad_art.dpad, pad_opacity)
	for arm, i in PAD_ARMS {
		if held & arm.bit != 0 {
			pad_sprite_draw(pad_art.arms[i], pad_opacity)
		}
	}
}

@(private)
pad_log :: proc(format: string, args: ..any) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		log_androidf(format, ..args)
	} else {
		fmt.eprintfln(format, ..args)
	}
}

// The renderer's output size, in pixels: the surface the pad is drawn on.
@(private)
pad_output_size :: proc() -> (w, h: i32) {
	sdl.GetRendererOutputSize(host.renderer, &w, &h)
	return
}

@(private)
pad_sprite_draw :: proc(s: Pad_Sprite, opacity: f32) {
	rect := s.rect
	sdl.SetTextureAlphaMod(s.tex, u8(255 * clamp(opacity, 0, 1)))
	sdl.RenderCopy(host.renderer, s.tex, nil, &rect)
}

// Draw the controls over the picture, each part lit while a finger holds it.
pad_draw :: proc() {
	w, h := pad_output_size()
	if w <= 0 || h <= 0 {
		return
	}
	l := pad_layout(w, h)
	if pad_art.w != w || pad_art.h != h {
		pad_art_build(l)
		pad_log("pad: laid out for %dx%d", w, h)
	}
	lw, lh: i32
	sdl.RenderGetLogicalSize(host.renderer, &lw, &lh)
	sdl.RenderSetLogicalSize(host.renderer, 0, 0)
	defer sdl.RenderSetLogicalSize(host.renderer, lw, lh)
	held := touch_held()
	if touch_custom.on {
		custom_draw(l, held)
	} else {
		cross_draw(held)
		for b, i in l.face {
			pad_sprite_draw(pad_art.keys[i][held & b.bit != 0 ? 1 : 0], pad_opacity)
		}
		for b, i in l.bars {
			pad_sprite_draw(pad_art.keys[len(l.face) + i][held & b.bit != 0 ? 1 : 0], pad_opacity)
		}
	}
	if age := sdl.GetTicks() - tap_mark.ms; tap_mark.ms != 0 && age < TAP_MARK_MS {
		pad_sprite_at(pad_art.mark, tap_mark.at, 1 - f32(age) / TAP_MARK_MS)
	}
}
