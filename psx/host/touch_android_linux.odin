// Touch controls for a phone: an on-screen pad, so a game made for a
// controller can be played with a thumb.
//
// SDL turns a touch into a synthetic mouse event, and the mouse already means
// the port's own panel (mouse.odin), so taps cannot double as pad buttons.
// Touch events are read directly instead (FINGERDOWN/FINGERMOTION/FINGERUP),
// and each region of the picture holds one pad button while a finger is in
// it. Regions are fractions of the picture, so they stay right at any window
// size or scale.
//
// The d-pad is the lower left, the four face buttons the lower right, Start
// and Select a strip across the top, L1/R1 down the right edge. Nothing is
// drawn: the regions are invisible and only respond to touch.
#+build linux:android
package psx_host

import sdl "vendor:sdl2"

// A rectangle of the picture, in fractions of its width and height.
Touch_Region :: struct {
	x0, y0, x1, y1: f32,
	bit:           u16,
	// The art file for the button, without its extension, from the app's
	// "controller" directory. Empty draws no art.
	art:           cstring,
}

// Touch events use coordinates normalized to the whole Android surface. The
// game picture is letterboxed, so the pad layout is intentionally in the
// surface's own normalized coordinates instead of the picture's.
TOUCH_MAX_FINGERS :: 8

TOUCH_REGIONS := [?]Touch_Region {
	// D-pad, lower left.
	{0.03, 0.70, 0.10, 0.84, PAD_LEFT,  "dpad_left"},
	{0.17, 0.70, 0.24, 0.84, PAD_RIGHT, "dpad_right"},
	{0.10, 0.58, 0.17, 0.70, PAD_UP,    "dpad_up"},
	{0.10, 0.84, 0.17, 0.96, PAD_DOWN,  "dpad_down"},

	// Face buttons, lower right.
	{0.84, 0.58, 0.92, 0.70, PAD_TRIANGLE, "triangle"},
	{0.84, 0.82, 0.92, 0.96, PAD_CROSS,    "cross"},
	{0.78, 0.70, 0.86, 0.82, PAD_SQUARE,   "square"},
	{0.90, 0.70, 0.98, 0.82, PAD_CIRCLE,   "circle"},

	// Start and Select, near the top centre.
	{0.46, 0.04, 0.54, 0.11, PAD_START,  "start"},
	{0.56, 0.04, 0.64, 0.11, PAD_SELECT, "select"},

	// Shoulder buttons along the upper sides.
	{0.03, 0.12, 0.16, 0.20, PAD_L1, "l1"},
	{0.84, 0.12, 0.97, 0.20, PAD_R1, "r1"},
}

// One finger's place in the pad. SDL gives a finger an id that is stable from
// down to up but not small (it is a pointer-sized value), so a slot is
// assigned on press and freed on release, keyed by that id.
Touch_Finger :: struct {
	id:   sdl.FingerID,
	bit:  u16,
	down: bool,
}

@(private)
touch: [TOUCH_MAX_FINGERS]Touch_Finger

// The region a point is in.
@(private)
touch_at :: proc(x, y: f32) -> (r: Touch_Region, ok: bool) {
	for region in TOUCH_REGIONS {
		if x >= region.x0 && x < region.x1 && y >= region.y0 && y < region.y1 {
			return region, true
		}
	}
	return {}, false
}

// The pad mask the fingers hold now, in the game's layout, or 0.
touch_held :: proc() -> u16 {
	held: u16
	for f in touch {
		if f.down {
			held |= f.bit
		}
	}
	if held == 0 {
		return 0
	}
	return pad_bits(pad_set(held))
}

// The slot of the finger `id`, or a free one if it is not down yet.
@(private)
touch_slot :: proc(id: sdl.FingerID) -> (i: int, ok: bool) {
	for s in 0 ..< TOUCH_MAX_FINGERS {
		f := touch[s]
		if f.down && f.id == id {
			return s, true
		}
	}
	for s in 0 ..< TOUCH_MAX_FINGERS {
		if !touch[s].down {
			return s, true
		}
	}
	return -1, false
}

// Handle a touch event; true when it was one. The caller passes these before
// the mouse cases so a finger does not also press the mouse.
touch_event :: proc(ev: sdl.Event) -> bool {
	#partial switch ev.type {
	case .FINGERDOWN:
		f := ev.tfinger
		r, in_a_region := touch_at(f.x, f.y)
		if !in_a_region {
			return true
		}
		i, ok := touch_slot(f.fingerId)
		if !ok {
			log_androidf("touch: no finger slot left for %v", f.fingerId)
			return true
		}
		touch[i] = {id = f.fingerId, bit = r.bit, down = true}
		// One hold is enough for the game's pad poll to see it, but a press
		// the game reads on a later tick would be lost, so the tap keeps the
		// button pressed for a short while too.
		press_for(r.bit, TAP_HOLD)
		log_androidf("touch: down %v %v bit %v", f.x, f.y, r.bit)
		return true
	case .FINGERMOTION:
		f := ev.tfinger
		i, ok := touch_slot(f.fingerId)
		if !ok {
			return true
		}
		if r, in_a_region := touch_at(f.x, f.y); in_a_region && r.bit != touch[i].bit {
			touch[i].bit = r.bit
			press_for(r.bit, TAP_HOLD)
		} else if !in_a_region {
			// Slid into a gap: the press ends, the slot keeps the finger so
			// the up still finds it.
			touch[i].bit = 0
		}
		return true
	case .FINGERUP:
		f := ev.tfinger
		i, ok := touch_slot(f.fingerId)
		if !ok {
			return true
		}
		log_androidf("touch: up %v %v bit %v", f.x, f.y, touch[i].bit)
		touch[i] = {}
		return true
	}
	return false
}
