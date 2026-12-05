// Touch controls for a phone: an on-screen pad, so a game made for a
// controller can be played with the thumbs.
//
// SDL would turn a touch into a synthetic mouse event, and the mouse already
// means the port's own panel (mouse.odin), so that is switched off. SDL also
// rewrites a finger's position into the renderer's logical canvas, which
// changes shape with the picture and has nothing outside it. So the fingers
// are taken by an event filter, which sees them first, as fractions of the
// whole surface: the surface the pad is drawn on (pad_draw_android_linux
// .odin), from the same layout (pad_layout).
//
// A finger put down off the pad is on the picture: dragged, it turns the
// camera as a mouse drag does; lifted where it went down, it is a tap, which
// the game takes (tap.odin).
#+build linux:android
package psx_host

import "base:runtime"
import "core:c"
import "core:math"
import "core:sync"
import "ps:core"
import sdl "vendor:sdl2"
import gpu "../gpu"

TOUCH_MAX_FINGERS :: 8
// Touches waiting for the game's thread: a finger's moves are merged, so
// this holds many presents' worth.
TOUCH_QUEUE :: 128
// How far a finger on the picture travels before it drags, of the screen's
// short side, and how long a still one may rest and still be a tap.
DRAG_SLOP :: 0.025
TAP_MS :: 400
// The mouse drag, in window pixels, that a finger crossing the screen's whole
// width is worth: half a turn at the default speed.
DRAG_WIDTH_PX :: 600

Touch_Event :: struct {
	kind: sdl.EventType,
	id:   sdl.FingerID,
	x, y: f32,
	ms:   u32,
}

// Filled on Android's UI thread, drained on the game's.
@(private)
touch_queue: struct {
	lock:   sync.Mutex,
	events: [TOUCH_QUEUE]Touch_Event,
	n:      int,
	// A touch did not fit: every finger is let go, so none sticks.
	lost:   bool,
}

Touch_Finger :: struct {
	id:   sdl.FingerID,
	down: bool,
	// Put down on the d-pad: it steers until lifted, however far it slides.
	dpad: bool,
	bits: u16,
	// Put down off the pad, on the picture: where and when, where it was last,
	// and whether it has moved far enough to be a drag.
	screen:   bool,
	dragging: bool,
	start:    [2]f32,
	last:     [2]f32,
	at:       u32,
}

// Where and when the last tap fell, in surface pixels: the pad marks it.
@(private)
tap_mark: struct {
	at: [2]f32,
	ms: u32,
}

@(private)
touch: [TOUCH_MAX_FINGERS]Touch_Finger

// A button of the pad: its centre and half size, in output pixels. A round
// one has hw == hh.
Pad_Button :: struct {
	bit:    u16,
	cx, cy: f32,
	hw, hh: f32,
}

// Where the pad's parts are on a screen of w x h pixels.
Pad_Layout :: struct {
	w, h:       f32,
	// The d-pad: its centre, and how far its arms reach.
	dx, dy, dr: f32,
	// Triangle, circle, cross, square.
	face:       [4]Pad_Button,
	// L2, L1, R2, R1, Select, Start.
	bars:       [6]Pad_Button,
}

