// Touch controls for a phone: an on-screen pad, so a game made for a
// controller can be played with the thumbs. Both consoles' hosts share it;
// a port may put its own controls in the pad's place (touch_port).
//
// SDL would turn a touch into a synthetic mouse event, and the mouse already
// means something of the host's own, so that is switched off. SDL also
// rewrites a finger's position into the renderer's logical canvas, which
// changes shape with the picture and has nothing outside it. So the fingers
// are taken by an event filter, which sees them first, as fractions of the
// whole surface: the surface the pad is drawn on (touch_draw.odin), from the
// same layout (pad_layout).
//
// TOUCH_UI=<w>x<h> shows the pad on a desktop, in a window of that size, and
// FINGER="<from>-<to>:<x>/<y>[><x2>/<y2>],..." puts a finger down at present
// `from`, moves it and lifts it at `to`, at fractions of the window: how the
// controls are tested without a phone.
package core

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strconv"
import "core:strings"
import "core:sync"
import sdl "vendor:sdl2"

TOUCH_MAX_FINGERS :: 8
// Touches waiting for the game's thread: a finger's moves are merged, so
// this holds many presents' worth.
TOUCH_QUEUE :: 128
// How far a finger off the pad travels before it drags, of the screen's
// short side, and how long a still one may rest and still be a tap.
TOUCH_DRAG_SLOP :: 0.025
TOUCH_TAP_MS :: 400
// Presents a press of the pad lasts at least: a tap shorter than a game
// tick still reaches the game. Two ticks at 15 per second.
TOUCH_HOLD :: 8
// A stick a finger steers: its reach in the screen's short side, and the
// parts of that which hold still and from which it leans all the way.
TOUCH_STICK_REACH :: 0.14
TOUCH_STICK_DEAD :: 0.15
TOUCH_STICK_FULL :: 0.72

Finger_Kind :: enum u8 {
	Down,
	Move,
	Up,
}

Touch_Event :: struct {
	kind: Finger_Kind,
	id:   i64,
	x, y: f32,
	ms:   u32,
}

// Which stick a finger steers.
Touch_Stick :: enum u8 {
	None,
	Left,
	Right,
}

Touch_Finger :: struct {
	id:     i64,
	down:   bool,
	// Put down on the d-pad: it steers until lifted, however far it slides.
	dpad:   bool,
	bits:   Buttons,
	// Put down on a button of a port's own, which it holds until lifted: that
	// button's action, if it has one (the port's numbering).
	button: bool,
	action: u8,
	// The stick a drag of this finger would steer, and the one it steers
	// once it drags: `start` is the stick's middle, which follows a finger
	// that outruns its reach, and `tilt` where it leans, x right and y down.
	stick_side: Touch_Stick,
	stick:      Touch_Stick,
	tilt:       [2]f32,
	// Put down off the pad, on the picture: where and when, where it was last,
	// and whether it has moved far enough to be a drag.
	screen:   bool,
	dragging: bool,
	start:    [2]f32,
	last:     [2]f32,
	at:       u32,
	// The port's own: a swipe's axis, once it has set off.
	axis:     u8,
	// Its screen is gone (touch_flush): it does nothing more until lifted.
	spent:    bool,
}

// What touch_port is told of.
Touch_Call :: enum u8 {
	// A finger went down at p. True when the port placed it (button, action,
	// d-pad or stick_side set as it likes); false leaves it to the pad.
	Down,
	// The player took a control: pressed or slid onto one, or steered a
	// stick. The return is ignored.
	Press,
	// A finger off the pad dragged to p. True when the port took the move;
	// false lets a stick finger steer its stick.
	Drag,
	// A finger off the pad was lifted where and soon after it went down: a
	// tap at p. The finger is already let go. The return is ignored.
	Tap,
}

// A port's own touch controls: told of each finger the pad does not take,
// and of each press. Nil, the pad is all.
touch_port: proc(call: Touch_Call, l: Pad_Layout, f: ^Touch_Finger, p: [2]f32) -> bool

// A touch screen's controls are shown and take its fingers.
touch_ui: bool
// The pad has the DualShock's two sticks (set before the first touch): a
// finger put down off the pad steers the stick on its half of the screen,
// and L3 and R3 are keys of their own.
touch_sticks: bool
// The window TOUCH_UI asks for, or {}.
touch_window: [2]i32
// Whether the mouse has acted as a finger (SDL_MOUSE_TOUCH_EVENTS=1); its
// presses then belong to the touch pad, not to the mouse's bindings.
touch_from_mouse: bool

touch_fingers: [TOUCH_MAX_FINGERS]Touch_Finger

// Where and when the last tap fell, in surface pixels: the pad marks it.
touch_mark: struct {
	at: [2]f32,
	ms: u32,
}

// Filled on Android's UI thread, drained on the game's.
@(private = "file")
touch_queue: struct {
	lock:   sync.Mutex,
	events: [TOUCH_QUEUE]Touch_Event,
	n:      int,
	// A touch did not fit: every finger is let go, so none sticks.
	lost:   bool,
}

// A key of the pad: its button, centre and half size, in output pixels. A
// round one has hw == hh.
Pad_Key :: struct {
	button: Pad_Button,
	cx, cy: f32,
	hw, hh: f32,
}

// Where the pad's parts are on a screen of w x h pixels.
Pad_Layout :: struct {
	w, h:       f32,
	// The d-pad: its centre, and how far its arms reach.
	dx, dy, dr: f32,
	// Triangle, circle, cross, square.
	face:       [4]Pad_Key,
	// L2, L1, R2, R1, Select, Start.
	bars:       [6]Pad_Key,
	// L3 and R3, above the d-pad and the face buttons: answered and shown
	// only with touch_sticks.
	thumbs:     [2]Pad_Key,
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
		{.Triangle, fx, fy - o, r, r},
		{.Circle, fx + o, fy, r, r},
		{.Cross, fx, fy + o, r, r},
		{.Square, fx - o, fy, r, r},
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
		{.L2, 0.2 * u, 0.085 * u, sw, sh},
		{.L1, 0.2 * u, 0.215 * u, sw, sh},
		{.R2, l.w - 0.2 * u, 0.085 * u, sw, sh},
		{.R1, l.w - 0.2 * u, 0.215 * u, sw, sh},
		{.Select, slct.x, slct.y, mw, mh},
		{.Start, strt.x, strt.y, mw, mh},
	}
	t, ty := 0.06 * u, l.h - 0.56 * u
	l.thumbs = {{.L3, l.dx, ty, t, t}, {.R3, fx, ty, t, t}}
	return
}

// Whether a finger put down here takes the d-pad.
pad_on_dpad :: proc(l: Pad_Layout, x, y: f32) -> bool {
	return math.hypot(x - l.dx, y - l.dy) <= 1.35 * l.dr
}

// The directions a finger steering the d-pad holds: the arm it points to,
// two of them within 15 degrees of a diagonal, none at the middle.
pad_dpad_bits :: proc(l: Pad_Layout, x, y: f32) -> (bits: Buttons) {
	vx, vy := x - l.dx, y - l.dy
	d := math.hypot(vx, vy)
	if d < 0.16 * l.dr {
		return
	}
	// Half the distance is cos 60: each arm takes 120 degrees, and
	// neighbours share 30.
	if vx > d / 2 {bits += {.Right}}
	if vx < -d / 2 {bits += {.Left}}
	if vy > d / 2 {bits += {.Down}}
	if vy < -d / 2 {bits += {.Up}}
	return
}

// The button a finger here holds, or none: the nearest face button in reach,
// or the shoulder, Select or Start it is on or just beside.
pad_button_bits :: proc(l: Pad_Layout, x, y: f32) -> (bits: Buttons) {
	best := max(f32)
	for b in l.face {
		d := math.hypot(x - b.cx, y - b.cy)
		if d <= 1.45 * b.hw && d < best {
			best, bits = d, {b.button}
		}
	}
	slack := 0.025 * min(l.w, l.h)
	for b in l.bars {
		// How far outside the bar's own edges.
		ox, oy := max(abs(x - b.cx) - b.hw, 0), max(abs(y - b.cy) - b.hh, 0)
		d := math.hypot(ox, oy)
		if ox <= slack && oy <= slack && d < best {
			best, bits = d, {b.button}
		}
	}
	if touch_sticks {
		for b in l.thumbs {
			d := math.hypot(x - b.cx, y - b.cy)
			if d <= b.hw + slack && d < best {
				best, bits = d, {b.button}
			}
		}
	}
	return
}

// TOUCH_UI and FINGER; touch screens are always on on a phone.
touch_env :: proc() {
	touch_ui = ODIN_PLATFORM_SUBTARGET == .Android
	if spec := env("TOUCH_UI"); spec != "" {
		w, _, h := strings.partition(spec, "x")
		width, wok := strconv.parse_int(w)
		height, hok := strconv.parse_int(h)
		if wok && hok && width > 0 && height > 0 {
			touch_ui, touch_window = true, {i32(width), i32(height)}
		}
	}
	if spec := env("FINGER"); spec != "" {
		parse_finger_script(spec)
	}
}

// Take the touches for the pad. Before the first event.
touch_init :: proc() {
	sdl.SetHint(sdl.HINT_TOUCH_MOUSE_EVENTS, "0")
	sdl.SetEventFilter(touch_filter, nil)
}

// Keep a finger's event for the pad, and out of SDL's queue.
@(private = "file")
touch_filter :: proc "c" (_: rawptr, ev: ^sdl.Event) -> c.int {
	kind: Finger_Kind
	#partial switch ev.type {
	case .FINGERDOWN:
		kind = .Down
	case .FINGERMOTION:
		kind = .Move
	case .FINGERUP:
		kind = .Up
	case:
		return 1
	}
	context = runtime.default_context()
	f := ev.tfinger
	// SDL_MOUSE_TOUCH_EVENTS=1 (a mouse, or a remote desktop's taps, standing
	// in for a finger): each such touch has a mouse press as its twin, which
	// SDL queues after this touch. The host drops the twin from then on, so a
	// tap does not press the mouse's own buttons too.
	if f.touchId == sdl.MOUSE_TOUCH_ID {
		touch_from_mouse = true
	}
	finger_put(kind, i64(f.fingerId), {f.x, f.y}, f.timestamp)
	return 0
}

// A finger at `p`, as fractions of the surface, for the game's thread.
finger_put :: proc(kind: Finger_Kind, id: i64, p: [2]f32, ms: u32) {
	sync.mutex_guard(&touch_queue.lock)
	q := &touch_queue
	if kind == .Move {
		#reverse for &last in q.events[:q.n] {
			if last.id != id {
				continue
			}
			if last.kind == .Move {
				last = {kind, id, p.x, p.y, ms}
				return
			}
			break
		}
	}
	if q.n == TOUCH_QUEUE {
		q.lost = true
		return
	}
	q.events[q.n] = {kind, id, p.x, p.y, ms}
	q.n += 1
}

// Apply the touches waiting, on a surface of w x h pixels, at present `now`.
touch_pump :: proc(w, h: i32, now: u64) {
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
		l := pad_layout(w, h)
		for e in events[:n] {
			touch_apply(l, e, now)
		}
	}
	if lost {
		touch_fingers = {}
	}
}

@(private = "file")
port_call :: proc(call: Touch_Call, l: Pad_Layout, f: ^Touch_Finger, p: [2]f32) -> bool {
	return touch_port != nil && touch_port(call, l, f, p)
}

@(private = "file")
touch_apply :: proc(l: Pad_Layout, e: Touch_Event, now: u64) {
	// The finger's slot, or a free one.
	slot, free := -1, -1
	for f, i in touch_fingers {
		if !f.down {
			free = i
		} else if f.id == e.id {
			slot = i
		}
	}
	p := [2]f32{e.x * l.w, e.y * l.h}
	switch e.kind {
	case .Down:
		if slot < 0 {
			slot = free
		}
		if slot < 0 {
			return
		}
		f := &touch_fingers[slot]
		f^ = {id = e.id, down = true}
		if !port_call(.Down, l, f, p) {
			f.dpad = pad_on_dpad(l, p.x, p.y)
			f.bits = f.dpad ? pad_dpad_bits(l, p.x, p.y) : pad_button_bits(l, p.x, p.y)
			if touch_sticks && !f.dpad && f.bits == {} {
				f.stick_side = p.x < l.w / 2 ? .Left : .Right
			}
		}
		if !f.dpad && !f.button && f.bits == {} {
			f.screen, f.start, f.last, f.at = true, p, p, e.ms
			return
		}
		port_call(.Press, l, f, p)
		if f.bits != {} {
			input_tap(0, f.bits, now + TOUCH_HOLD)
			device_used(.PlayStation)
		}
	case .Move:
		if slot >= 0 && !touch_fingers[slot].spent {
			f := &touch_fingers[slot]
			if f.screen {
				touch_drag(l, f, p)
				return
			}
			if f.dpad {
				f.bits = pad_dpad_bits(l, p.x, p.y)
			} else if !f.button {
				// The console's pad lets a thumb roll across its buttons.
				f.bits = pad_button_bits(l, p.x, p.y)
			}
			if f.bits != {} {
				port_call(.Press, l, f, p)
			}
		}
	case .Up:
		if slot >= 0 {
			f := touch_fingers[slot]
			touch_fingers[slot] = {}
			if f.screen && !f.dragging && e.ms - f.at <= TOUCH_TAP_MS {
				port_call(.Tap, l, &f, f.start)
			}
		}
	}
}

// A finger off the pad moved to `p`.
@(private = "file")
touch_drag :: proc(l: Pad_Layout, f: ^Touch_Finger, p: [2]f32) {
	u := min(l.w, l.h)
	if !f.dragging {
		if math.hypot(p.x - f.start.x, p.y - f.start.y) < TOUCH_DRAG_SLOP * u {
			return
		}
		f.dragging = true
		f.stick = f.stick_side
	}
	if port_call(.Drag, l, f, p) || f.stick == .None {
		return
	}
	port_call(.Press, l, f, p)
	reach := TOUCH_STICK_REACH * u
	v := p - f.start
	if n := linalg.length(v); n > reach {
		v *= reach / n
		f.start = p - v
	}
	f.last = p
	lean := linalg.length(v) / reach
	tilt := clamp((lean - TOUCH_STICK_DEAD) / (TOUCH_STICK_FULL - TOUCH_STICK_DEAD), 0, 1)
	f.tilt = tilt == 0 ? {} : v / reach * (tilt / lean)
}

// Where the fingers lean the sticks, x right and y down; a later finger on a
// stick wins.
touch_tilts :: proc() -> (left, right: [2]f32) {
	for f in touch_fingers {
		if !f.down {
			continue
		}
		#partial switch f.stick {
		case .Left:
			left = f.tilt
		case .Right:
			right = f.tilt
		}
	}
	return
}

// Spend the fingers now down: the screen they were put on is gone, and none
// is to hold a button, walk or tap on the next one.
touch_flush :: proc() {
	for &f in touch_fingers {
		if f.down {
			f = {id = f.id, down = true, spent = true}
		}
	}
}

// Let every finger go (the app lost the screen: lifts there go unreported).
touch_release :: proc() {
	touch_fingers = {}
	sync.mutex_guard(&touch_queue.lock)
	touch_queue.n = 0
}

// The buttons the fingers hold.
touch_held :: proc() -> (held: Buttons) {
	for f in touch_fingers {
		if f.down {
			held += f.bits
		}
	}
	return
}

@(private = "file")
Scripted_Finger :: struct {
	from, to: u64,
	a, b:     [2]f32,
}

@(private = "file")
finger_script: [dynamic]Scripted_Finger

@(private = "file")
parse_finger_script :: proc(spec: string) {
	rest := spec
	for item in strings.split_iterator(&rest, ",") {
		when_, _, where_ := strings.partition(item, ":")
		from, _, to := strings.partition(when_, "-")
		a, moved, b := strings.partition(where_, ">")
		f, fok := strconv.parse_u64(from)
		t, tok := strconv.parse_u64(to)
		p, pok := parse_fraction(a)
		q, qok := p, pok
		if moved != "" {
			q, qok = parse_fraction(b)
		}
		if !fok || !tok || !pok || !qok || t <= f {
			fmt.eprintf("%sFINGER: bad entry %s\n", ENV_PREFIX, item)
			continue
		}
		append(&finger_script, Scripted_Finger{f, t, p, q})
	}
}

@(private = "file")
parse_fraction :: proc(s: string) -> (p: [2]f32, ok: bool) {
	x, _, y := strings.partition(s, "/")
	px := strconv.parse_f32(x) or_return
	py := strconv.parse_f32(y) or_return
	return {px, py}, true
}

// The scripted fingers' events due at present `now`.
run_finger_script :: proc(now: u64) {
	for s, i in finger_script {
		if now < s.from || now > s.to {
			continue
		}
		t := f32(now - s.from) / f32(s.to - s.from)
		p := s.a + (s.b - s.a) * t
		kind := now == s.from ? Finger_Kind.Down : now == s.to ? Finger_Kind.Up : Finger_Kind.Move
		finger_put(kind, i64(1000 + i), p, u32(now * 1000 / 60))
	}
}
