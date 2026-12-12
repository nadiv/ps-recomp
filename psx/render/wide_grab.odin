// Grabs of the console's screen into texture memory, kept with the wide
// picture's margins beside them (wide_grab_keep), and the quads drawn from
// them carried out into the margins (wide_grab_sides).
//
// Fou-Lu's Eraser copies the screen in two halves of 160 columns to (320, 256)
// and (512, 256), then draws it back as a grid of 32x24 quads that hold still
// for a moment and then fly apart. VRAM's copy holds the console's columns
// alone, so the margins showed none of it: a 4:3 square of the scene, in
// black. A grab reaching the console's left or right edge keeps that margin,
// and a quad of its edge column at the console's screen edge gets one beside
// it, out to the wide picture's edge, as wide_feed does for a quad of the
// frame buffer itself.
package psx_render

import io "../io"

// Grabs kept at once.
@(private = "file")
GRAB_KEEP :: 4

@(private = "file")
Grab :: struct {
	// The copy's place in VRAM, and which margins lie beside it in
	// grabs.pix: the left one left of x when the copy began at the console's
	// first column, the right one right of x + w when it ended at its last.
	x, y, w, h:  i32,
	left, right: bool,
}

@(private)
grabs: struct {
	// Laid out as VRAM: each kept grab's copy as VRAM holds it, and the
	// margins beside it (Prim_Mode.from_grab reads it).
	pix:  []u16,
	list: [GRAB_KEEP]Grab,
	n:    int,
}

// After move_image's grab (wide_grabs) of the console's columns sx ..< sx + w,
// rows sy ..< sy + h, to dx, dy: keep it, with the margin beside whichever
// edge of the console's columns it reaches. At the console's resolution only,
// where the wide target holds VRAM's kind of pixel. Not in a pass, which
// draws the frame again, with the frame's grab kept already, and whose VRAM
// is put back after it.
@(private)
wide_grab_keep :: proc(sx, sy, dx, dy, w, h: i32) #no_bounds_check {
	left, right := sx == 0, sx + w == WIDE_COLS
	if io.events_frozen || wide.t.shift != 0 || !(left || right) || w <= 0 || w > WIDE_COLS || h <= 0 || h > VRAM_H {
		return
	}
	n := wide.margin
	// Queued draws may read the copies (from_grab), and the margins are the
	// wide target's.
	raster_sync()
	if grabs.pix == nil {
		grabs.pix = make([]u16, VRAM_W * VRAM_H)
	}
	g := Grab{dx, dy, w, h, left, right}
	grab_drop(grab_span(g), dy, h)
	if grabs.n == GRAB_KEEP {
		copy(grabs.list[:], grabs.list[1:])
		grabs.n -= 1
	}
	grabs.list[grabs.n] = g
	grabs.n += 1
	t := &wide.t
	for y in 0 ..< h {
		row := vram_row(dy + y)
		from := ((sy + y) & (VRAM_H - 1)) * t.w
		for x in 0 ..< w {
			c := row + ((dx + x) & (VRAM_W - 1))
			grabs.pix[c] = vram[c]
		}
		for x in 0 ..< (left ? n : 0) {
			grabs.pix[row + ((dx - n + x) & (VRAM_W - 1))] = t.pix[from + x]
		}
		for x in 0 ..< (right ? n : 0) {
			grabs.pix[row + ((dx + w + x) & (VRAM_W - 1))] = t.pix[from + n + WIDE_COLS + x]
		}
	}
}

// VRAM's x, y, w x h is written (other than by a grab's own copy): the grabs
// kept there are gone. Not in a pass, whose writes VRAM is put back from.
@(private)
wide_grab_touch :: #force_inline proc(x, y, w, h: i32) {
	if grabs.n > 0 && !io.events_frozen {
		grab_drop({x, w}, y, h)
	}
}

// Forget every kept grab (VRAM replaced, the margins changed).
@(private)
wide_grab_forget :: proc() {
	grabs.n = 0
}

// A grab's columns in grabs.pix, its margins with it: first and count.
@(private = "file")
grab_span :: proc(g: Grab) -> [2]i32 {
	n := wide.margin
	x, w := g.x, g.w
	if g.left {
		x, w = x - n, w + n
	}
	if g.right {
		w += n
	}
	return {x, w}
}

// Drop the kept grabs whose columns meet span (first, count) in rows y ..< y + h.
@(private = "file")
grab_drop :: proc(span: [2]i32, y, h: i32) {
	cols, rows := cell_span(span.x, span.y), cell_rows(y, h)
	k := 0
	for g in grabs.list[:grabs.n] {
		if cell_span(g.x, g.w) & cols == 0 || cell_rows(g.y, g.h) & rows == 0 {
			grabs.list[k] = g
			k += 1
		}
	}
	grabs.n = k
}

// The kept grab textured quad vs reads (page st.tex_x, st.tex_y), if any.
@(private = "file")
grab_of :: proc(st: ^Draw_State, vs: []Vertex) -> (Grab, bool) {
	next: for g in grabs.list[:grabs.n] {
		for v in vs {
			col, row := st.tex_x + v.u, st.tex_y + v.v
			if col < g.x || col > g.x + g.w || row < g.y || row > g.y + g.h {
				continue next
			}
		}
		return g, true
	}
	return {}, false
}

// After wide_polygon_draw's own copy of quad vs (corners top left, top right,
// bottom left, bottom right) under wide environment w, from the console's
// state st: when it reads a kept grab, and a side lies at the console's
// screen edge reading the grab's edge column on that side, a quad beside it
// out to the wide picture's edge, reading on into the margin kept there. A
// quad away from the edge (one flying off) gets none.
@(private)
wide_grab_sides :: proc(w: ^Plot_Env, st: ^Draw_State, m: ^Prim_Mode, vs: []Vertex) {
	if grabs.n == 0 || wide.t.shift != 0 || !m.textured || len(vs) != 4 || st.tp != 2 || st.x1 != 0 || st.x2 != WIDE_COLS - 1 {
		return
	}
	g, ok := grab_of(st, vs)
	if !ok {
		return
	}
	n := wide.margin
	off := st.off_x
	page := st.tex_x
	left := g.left && min(vs[0].x, vs[2].x) - off <= FEEDBACK_EDGE && page + min(vs[0].u, vs[2].u) <= g.x + FEEDBACK_EDGE
	right := g.right && max(vs[1].x, vs[3].x) - off >= WIDE_COLS - FEEDBACK_EDGE && page + max(vs[1].u, vs[3].u) >= g.x + g.w - FEEDBACK_EDGE
	if !left && !right {
		return
	}
	wm := m^
	wm.from_grab = true
	defer w.st.tex_x = page
	if left {
		// The side carried on out past the edge (wide_along); texture
		// coordinates cannot go below 0, so the page moves left by as much
		// as the far corners need and u forward by the same.
		reach := n + max(vs[0].x, vs[2].x) - off + 2
		b, e := wide_along(vs[1], vs[0], n, -reach), wide_along(vs[3], vs[2], n, -reach)
		top := max(max(vs[0].u, vs[2].u), max(b.u, e.u))
		slide := clamp(-min(b.u, e.u), 0, max(255 - top, 0))
		w.st.tex_x = page - slide
		a, c := wide_vertex(vs[0], n), wide_vertex(vs[2], n)
		a.u, c.u = a.u + slide, c.u + slide
		b.u, e.u = clamp(b.u + slide, 0, 255), clamp(e.u + slide, 0, 255)
		b.v, e.v = clamp(b.v, 0, 255), clamp(e.v, 0, 255)
		draw_triangle(&wide.t, w, &wm, b, a, e)
		draw_triangle(&wide.t, w, &wm, a, e, c)
	}
	if right {
		// The same out to the right edge: u past 255 moves the page right
		// and u back by the same.
		reach := n + WIDE_COLS - (min(vs[1].x, vs[3].x) - off) + 2
		b, e := wide_along(vs[0], vs[1], n, reach), wide_along(vs[2], vs[3], n, reach)
		slide := clamp(max(b.u, e.u) - 255, 0, min(vs[1].u, vs[3].u))
		w.st.tex_x = page + slide
		a, c := wide_vertex(vs[1], n), wide_vertex(vs[3], n)
		a.u, c.u = a.u - slide, c.u - slide
		b.u, e.u = clamp(b.u - slide, 0, 255), clamp(e.u - slide, 0, 255)
		b.v, e.v = clamp(b.v, 0, 255), clamp(e.v, 0, 255)
		draw_triangle(&wide.t, w, &wm, a, b, c)
		draw_triangle(&wide.t, w, &wm, b, c, e)
	}
}
