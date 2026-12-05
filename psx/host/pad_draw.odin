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
	// The port's stick: its ring and its knob.
	ring, knob: Pad_Sprite,
	// The port's buttons drawn so far, kept by their looks.
	custom:   [CUSTOM_SPRITES]Custom_Sprite,
	custom_n: int,
}

@(private)
CUSTOM_SPRITES :: 96

@(private)
Custom_Look :: struct {
	label:  string,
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
canvas_paint :: proc(cv: ^Pad_Canvas, s: Pad_Shape, color: [4]f32, rim: f32 = 0, stroke: f32 = 0) {
	for y in 0 ..< cv.h {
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
	reach := STICK_REACH * min(l.w, l.h)
	cv, mid = canvas_make(2 * reach, 2 * reach)
	canvas_paint(&cv, Pad_Box{mid, {reach, reach}, reach}, PAD_BASE)
	canvas_paint(&cv, Pad_Box{mid, {reach, reach}, reach}, PAD_RIM, rim = max(2, 0.025 * reach))
	pad_art.ring = canvas_sprite(cv, mid.x, mid.y)
	knob := 0.45 * reach
	cv, mid = canvas_make(2 * knob, 2 * knob)
	canvas_paint(&cv, Pad_Box{mid, {knob, knob}, knob}, PAD_BASE_HELD)
	canvas_paint(&cv, Pad_Box{mid, {knob, knob}, knob}, PAD_RIM_HELD, rim = max(2, 0.09 * knob))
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

// A button of the port's: a circle, or a pill with its label or arrow.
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
	half := [2]f32{f32(look.hw), f32(look.hh)}
	cv, mid := canvas_make(2 * half.x, 2 * half.y)
	shape := Pad_Box{mid, half, min(half.x, half.y)}
	canvas_paint(&cv, shape, look.held ? PAD_BASE_HELD : PAD_BASE)
	canvas_paint(&cv, shape, look.held ? PAD_RIM_HELD : PAD_RIM, rim = max(2, 0.07 * min(half.x, half.y)))
	r := 0.45 * min(half.x, half.y)
	d: [2]f32
	switch look.glyph {
	case .None:
		// A word in a circle sits small; a pill is made for its word.
		round := half.x <= half.y
		if look.label != "" {
			canvas_text(&cv, look.label, mid, (round ? 0.42 : 0.72) * half.y, (round ? 1.5 : 1.6) * half.x, PAD_INK)
		}
	case .Up:
		d = {0, -1}
	case .Down:
		d = {0, 1}
	case .Left:
		d = {-1, 0}
	case .Right:
		d = {1, 0}
	case .Triangle:
		symbol_paint(&cv, mid, PAD_TRIANGLE, r, PAD_SYMBOL[0])
	case .Circle:
		symbol_paint(&cv, mid, PAD_CIRCLE, r, PAD_SYMBOL[1])
	case .Cross:
		symbol_paint(&cv, mid, PAD_CROSS, r, PAD_SYMBOL[2])
	case .Square:
		symbol_paint(&cv, mid, PAD_SQUARE, r, PAD_SYMBOL[3])
	}
	if d != {} {
		side := [2]f32{-d.y, d.x} * r
		tip, base := mid + d * 0.55 * r, mid - d * 0.35 * r
		lines := Pad_Lines{n = 2, r = 0.16 * r}
		lines.seg[0] = {base + side, tip}
		lines.seg[1] = {tip, base - side}
		canvas_paint(&cv, lines, PAD_INK)
	}
	s := canvas_sprite(cv, mid.x, mid.y)
	pad_art.custom[pad_art.custom_n] = {look, s}
	pad_art.custom_n += 1
	return s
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
		lit := c.bits != 0 && held & c.bits == c.bits || c.action != 0 && touch_holds_action(c.action)
		pad_sprite_at(custom_sprite({c.label, c.glyph, i32(half.x), i32(half.y), lit}), centre, pad_opacity)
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
