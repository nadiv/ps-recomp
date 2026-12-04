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
}

// The largest screen picture the regions are laid out for. A finger's
// coordinates arrive normalised against the window, which includes the
// letterbox bars a 4:3 picture leaves on a 20:9 screen; these are the
// fractions of the picture itself, converted in touch_at.
TOUCH_MAX_FINGERS :: 10

TOUCH_REGIONS := [?]Touch_Region {
	// D-pad, lower left: a cross of four, so a thumb can slide between
	// directions without lifting.
	{0.00, 0.62, 0.11, 0.82, PAD_LEFT},
	{0.11, 0.62, 0.22, 0.82, PAD_RIGHT},
	{0.04, 0.50, 0.18, 0.62, PAD_UP},
	{0.04, 0.82, 0.18, 0.94, PAD_DOWN},

	// Face buttons, lower right.
	{0.78, 0.62, 0.88, 0.74, PAD_TRIANGLE},
	{0.78, 0.86, 0.88, 0.98, PAD_CROSS},
	{0.72, 0.74, 0.82, 0.86, PAD_SQUARE},
	{0.84, 0.74, 0.94, 0.86, PAD_CIRCLE},

	// Start and Select, across the top and out of the picture's centre.
	{0.40, 0.00, 0.60, 0.09, PAD_START},
	{0.60, 0.00, 0.72, 0.09, PAD_SELECT},

	// L1 and R1, down the right edge.
	{0.92, 0.12, 1.00, 0.26, PAD_L1},
	{0.92, 0.28, 1.00, 0.42, PAD_R1},
}

// Which finger is in which region. SDL's id is stable from down to up, so a
// finger that slides out still releases the button it pressed.
@(private)
touch: struct {
	// Held buttons, active-low as the pad's own masks are, one entry per
	// finger.
	bits: [TOUCH_MAX_FINGERS]u16,
	down: [TOUCH_MAX_FINGERS]bool,
}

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
	for i in 0 ..< TOUCH_MAX_FINGERS {
		if touch.down[i] {
			held |= touch.bits[i]
		}
	}
	if held == 0 {
		return 0
	}
	return pad_bits(pad_set(held))
}

// Handle a touch event; true when it was one. The caller polls these before
// the mouse cases so a finger does not also press the mouse.
touch_event :: proc(ev: sdl.Event) -> bool {
	#partial switch ev.type {
	case .FINGERDOWN:
		f := ev.tfinger
		i := int(f.fingerId)
		if i < 0 || i >= TOUCH_MAX_FINGERS {
			return true
		}
		if r, ok := touch_at(f.x, f.y); ok {
			// A finger on a region holds it: down, and until up.
			touch.down[i] = true
			touch.bits[i] = r.bit
			// One hold is enough for the game's pad poll to see it, but a
			// press that the game reads on a later tick would be lost, so
			// the tap keeps the button pressed for a short while too.
			press_for(r.bit, TAP_HOLD)
		}
		return true
	case .FINGERMOTION:
		f := ev.tfinger
		i := int(f.fingerId)
		if i < 0 || i >= TOUCH_MAX_FINGERS || !touch.down[i] {
			return true
		}
		if r, ok := touch_at(f.x, f.y); ok && r.bit != touch.bits[i] {
			touch.bits[i] = r.bit
			press_for(r.bit, TAP_HOLD)
		} else if !ok {
			// Slid into a gap: the press ends, the finger keeps its slot so
			// the up still clears it.
			touch.bits[i] = 0
		}
		return true
	case .FINGERUP:
		i := int(ev.tfinger.fingerId)
		if i >= 0 && i < TOUCH_MAX_FINGERS {
			touch.down[i] = false
			touch.bits[i] = 0
		}
		return true
	}
	return false
}
