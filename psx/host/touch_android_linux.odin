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

pad_layout :: proc(w, h: i32) -> (l: Pad_Layout) {
	l.w, l.h = f32(w), f32(h)
	// Everything is sized from the screen's short side (its height, held
	// sideways), so a longer phone only moves the two hands apart.
	u := f32(min(w, h))
	l.dx, l.dy, l.dr = 0.28 * u, l.h - 0.25 * u, 0.19 * u
	fx, fy := l.w - 0.31 * u, l.h - 0.27 * u
	r, o := 0.078 * u, 0.14 * u
	l.face = {
		{PAD_TRIANGLE, fx, fy - o, r, r},
		{PAD_CIRCLE, fx + o, fy, r, r},
		{PAD_CROSS, fx, fy + o, r, r},
		{PAD_SQUARE, fx - o, fy, r, r},
	}
	sw, sh := 0.11 * u, 0.05 * u
	mw, mh := 0.095 * u, 0.0375 * u
	// Select and Start sit at the bottom, between the two hands; a screen too
	// narrow for them side by side there (a tablet nearer square) stacks them.
	y := l.h - 0.075 * u
	slct, strt := [2]f32{l.w / 2 - 0.13 * u, y}, [2]f32{l.w / 2 + 0.13 * u, y}
	if l.w < 1.65 * u {
		slct, strt = {l.w / 2, y - 0.11 * u}, {l.w / 2, y}
	}
	l.bars = {
		{PAD_L2, 0.2 * u, 0.085 * u, sw, sh},
		{PAD_L1, 0.2 * u, 0.215 * u, sw, sh},
		{PAD_R2, l.w - 0.2 * u, 0.085 * u, sw, sh},
		{PAD_R1, l.w - 0.2 * u, 0.215 * u, sw, sh},
		{PAD_SELECT, slct.x, slct.y, mw, mh},
		{PAD_START, strt.x, strt.y, mw, mh},
	}
	return
}

// Whether a finger put down here takes the d-pad.
pad_on_dpad :: proc(l: Pad_Layout, x, y: f32) -> bool {
	return math.hypot(x - l.dx, y - l.dy) <= 1.35 * l.dr
}

// The directions a finger steering the d-pad holds: the arm it points to,
// two of them within 15 degrees of a diagonal, none at the middle.
pad_dpad_bits :: proc(l: Pad_Layout, x, y: f32) -> (bits: u16) {
	vx, vy := x - l.dx, y - l.dy
	d := math.hypot(vx, vy)
	if d < 0.16 * l.dr {
		return 0
	}
	// Half the distance is cos 60: each arm takes 120 degrees, and
	// neighbours share 30.
	if vx > d / 2 {bits |= PAD_RIGHT}
	if vx < -d / 2 {bits |= PAD_LEFT}
	if vy > d / 2 {bits |= PAD_DOWN}
	if vy < -d / 2 {bits |= PAD_UP}
	return
}

// The button a finger here holds, or 0: the nearest face button in reach, or
// the shoulder, Select or Start it is on or just beside.
pad_button_bits :: proc(l: Pad_Layout, x, y: f32) -> (bit: u16) {
	best := max(f32)
	for b in l.face {
		d := math.hypot(x - b.cx, y - b.cy)
		if d <= 1.45 * b.hw && d < best {
			best, bit = d, b.bit
		}
	}
	slack := 0.025 * min(l.w, l.h)
	for b in l.bars {
		// How far outside the bar's own edges.
		ox, oy := max(abs(x - b.cx) - b.hw, 0), max(abs(y - b.cy) - b.hh, 0)
		d := math.hypot(ox, oy)
		if ox <= slack && oy <= slack && d < best {
			best, bit = d, b.bit
		}
	}
	return
}

// Take the touches for the pad. Before the first event.
touch_init :: proc() {
	sdl.SetHint(sdl.HINT_TOUCH_MOUSE_EVENTS, "0")
	sdl.SetEventFilter(touch_filter, nil)
}

// Keep a finger's event for the pad, and out of SDL's queue.
@(private)
touch_filter :: proc "c" (_: rawptr, ev: ^sdl.Event) -> c.int {
	#partial switch ev.type {
	case .FINGERDOWN, .FINGERMOTION, .FINGERUP:
	case:
		return 1
	}
	context = runtime.default_context()
	f := ev.tfinger
	touch_push({ev.type, f.fingerId, f.x, f.y, f.timestamp})
	return 0
}

@(private)
touch_push :: proc(e: Touch_Event) {
	sync.mutex_guard(&touch_queue.lock)
	q := &touch_queue
	if e.kind == .FINGERMOTION {
		#reverse for &last in q.events[:q.n] {
			if last.id != e.id {
				continue
			}
			if last.kind == .FINGERMOTION {
				last = e
				return
			}
			break
		}
	}
	if q.n == TOUCH_QUEUE {
		q.lost = true
		return
	}
	q.events[q.n] = e
	q.n += 1
}

// Apply the touches waiting (poll_events).
touch_pump :: proc() {
	events: [TOUCH_QUEUE]Touch_Event
	n: int
	lost: bool
	{
		sync.mutex_guard(&touch_queue.lock)
		n, lost = touch_queue.n, touch_queue.lost
		copy(events[:n], touch_queue.events[:n])
		touch_queue.n, touch_queue.lost = 0, false
	}
	if n > 0 {
		l := pad_layout(pad_output_size())
		for e in events[:n] {
			touch_apply(l, e)
		}
	}
	if lost {
		touch = {}
	}
}

@(private)
touch_apply :: proc(l: Pad_Layout, e: Touch_Event) {
	// The finger's slot, or a free one.
	slot, free := -1, -1
	for f, i in touch {
		if !f.down {
			free = i
		} else if f.id == e.id {
			slot = i
		}
	}
	x, y := e.x * l.w, e.y * l.h
	#partial switch e.kind {
	case .FINGERDOWN:
		if slot < 0 {
			slot = free
		}
		if slot < 0 {
			return
		}
		f := &touch[slot]
		f^ = {id = e.id, down = true, dpad = pad_on_dpad(l, x, y)}
		f.bits = f.dpad ? pad_dpad_bits(l, x, y) : pad_button_bits(l, x, y)
		if !f.dpad && f.bits == 0 {
			f.screen, f.start, f.last, f.at = true, {x, y}, {x, y}, e.ms
			return
		}
		// The player has the controls: a tap's walk ends.
		taps.stopped = true
		if f.bits != 0 {
			// A tap shorter than a game tick still reaches the game.
			press_for(f.bits, TAP_HOLD)
			core.device_used(.PlayStation)
		}
	case .FINGERMOTION:
		if slot >= 0 {
			f := &touch[slot]
			if f.screen {
				touch_drag(l, f, {x, y})
				return
			}
			f.bits = f.dpad ? pad_dpad_bits(l, x, y) : pad_button_bits(l, x, y)
			taps.stopped ||= f.bits != 0
		}
	case .FINGERUP:
		if slot >= 0 {
			f := touch[slot]
			touch[slot] = {}
			if f.screen && !f.dragging && e.ms - f.at <= TAP_MS {
				touch_tap(l, f.start)
			}
		}
	}
}

// A finger on the picture moved to `p`.
@(private)
touch_drag :: proc(l: Pad_Layout, f: ^Touch_Finger, p: [2]f32) {
	if !f.dragging {
		if math.hypot(p.x - f.start.x, p.y - f.start.y) < DRAG_SLOP * min(l.w, l.h) {
			return
		}
		f.dragging = true
	}
	mouse_drag_add((p - f.last) / l.w * DRAG_WIDTH_PX)
	f.last = p
}

// A tap at surface pixel `p`: where that is on the game's screen, out of the
// letterboxed canvas and past its sides' extra columns (logical_size_sync).
@(private)
touch_tap :: proc(l: Pad_Layout, p: [2]f32) {
	if gpu.display.w <= 0 || gpu.display.h <= 0 {
		return
	}
	cw := f32(canvas_width())
	scale := min(l.w / cw, l.h / WINDOW_H)
	at := (p - [2]f32{l.w - cw * scale, l.h - WINDOW_H * scale} / 2) / scale
	at.x -= f32(canvas_4x3().x)
	tap_mark = {p, sdl.GetTicks()}
	tap_put(at * {f32(gpu.display.w) / WINDOW_W, f32(gpu.display.h) / WINDOW_H})
}

// Let every finger go (the app lost the screen: lifts there go unreported).
touch_release :: proc() {
	touch = {}
	sync.mutex_guard(&touch_queue.lock)
	touch_queue.n = 0
}

// The buttons the fingers hold, in the game's layout.
touch_held :: proc() -> (held: u16) {
	for f in touch {
		if f.down {
			held |= f.bits
		}
	}
	return
}
