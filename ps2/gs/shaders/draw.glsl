// Shared by the primitive shaders: vertex and drawing-state layouts (Hw_Vert
// and Hw_State in ../gpu.odin) and the push constants.

struct Vert {
	float x, y, zf; // window-relative GS pixels; z as a float for interpolation
	uint zi;        // z exactly, used when the primitive's z is constant
	uint c;         // r, g, b, a in 0..255, a byte each from the low (RGBA8)
	float s, t, q;  // STQ, or U, V (texels) when FST
	float fog;
	uint state;     // Hw_State index; bit 31: constant z
	float smin, tmin, smax, tmax; // texel range uv_clamp keeps U, V in
	uint pad0, pad1;
};

struct State {
	uint fbp, fbw, fpsm, fbmsk;
	uint zbp, zpsm, flags;
	uint sx0, sx1, sy0, sy1;
	uint atst, aref, afail, ztst;
	uint blend; // A | B << 2 | C << 4 | D << 6
	uint fix, fogcol;
	uint tbp, tbw, tpsm, tw, th, tfx, cpsm, csa;
	uint wrap;  // WMS | WMT << 2
	uint umm, vmm; // MINU | MAXU << 16, MINV | MAXV << 16
	uint ta;    // TA0 | TA1 << 8
	uint clut;  // word offset of this primitive's CLUT copy
	uint mip;   // LCM | MXL << 1 | MMIN << 4 | L << 7 | K << 16
	uint mtb[6]; // levels 1..6: TBP | TBW << 16
	uint dec;    // word offset of the decoded texture in pc.dec, 0 for none
	uint dec_ls; // its words per layer
};

#define F_TME (1u << 0)
#define F_FGE (1u << 1)
#define F_ABE (1u << 2)
#define F_FST (1u << 3)
#define F_ATE (1u << 4)
#define F_DATE (1u << 5)
#define F_DATM (1u << 6)
#define F_ZTE (1u << 7)
#define F_ZMSK (1u << 8)
#define F_PABE (1u << 9)
#define F_FBA (1u << 10)
#define F_COLCLAMP (1u << 11)
#define F_TCC (1u << 12)
#define F_BILINEAR (1u << 13)
#define F_AEM (1u << 14)
#define F_SNAP (1u << 15) // the texture is read from pc.snap
// The texture is a texture pack's replacement (../texpack.odin), read from
// pc.pack at dec; bits 17-18 are its k, 2^k times the texture's size a side.
#define F_PACK (1u << 16)
#define PK_SHIFT 17u
// The texture is the frame, each pixel sampling its own position: read in
// place inside the interlock (../gpu.odin own_pixel).
#define F_OWN (1u << 19)
// The frame and depth buffers share a page while depth is written
// (../gpu.odin Hw_Flag.ZFB).
#define F_ZFB (1u << 20)
// SCANMSK masks the even rows, or with F_SCAN_ODD the odd rows
// (../gpu.odin Hw_Flag.SCAN).
#define F_SCAN (1u << 21)
#define F_SCAN_ODD (1u << 22)

layout(buffer_reference, std430, buffer_reference_align = 16) buffer Verts {
	Vert v[];
};
// readonly restrict: prim.frag's wave-uniform State reads become scalar loads.
layout(buffer_reference, std430, buffer_reference_align = 4) readonly restrict buffer States {
	State s[];
};
// Decoded textures, page copies, pack textures and CLUTs: written only by
// decode.comp, hw_snap's copy, tpack_upload's copy and the CLUT dispatches, before the barrier ahead of the draws that read them, so
// they need no coherent loads.
layout(buffer_reference, std430, buffer_reference_align = 4) readonly restrict buffer Plain {
	uint w[];
};

layout(push_constant) uniform PC {
	Words vram;
	States states;
	Plain cluts;
	Verts verts;
	Plain dec;
	Plain snap; // local memory's layout, the texture's pages before the primitive
	Plain pack; // texture pack replacements (../texpack.odin)
	uint scale;
} pc;
