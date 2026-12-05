package ps2_mem

// Vblanks left in the IPU decode window: the IPU sets it at each picture
// decode (IDEC, BDEC, VDEC, FDEC), and the texture dump (gs/texdump.odin)
// counts it down at each vblank and dumps no texture while it is not 0, so
// no movie frame is dumped. Sofdec (Okami) decodes into RAM and the EE
// builds the frame it uploads from that, so the upload itself carries no
// mark of the IPU.
ipu_decode_left: u32

// The vblank of a decode and the 2 after it.
IPU_DECODE_VBLANKS :: 3
