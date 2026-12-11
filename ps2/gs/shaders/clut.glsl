// The CLUT job ring (gpu.odin `Clut_Job`), as clut.comp and clut_list.comp
// read it. Include after common.glsl.

// Clut_Job: cpsm, cbp, cbw, cou, cov, csm2, n, base, out, then pend[16]
// (ring index | base << 13 | n << 22; n = 0: none).
const uint JOB = 25u;

// Entry k (k < n) of the load of the job at word o of jobs, from
// native-resolution local memory (VR, LB 0): ../mem.odin `clut_load`'s read.
uint clut_read(Words jobs, uint o, uint k) {
	uint cpsm = jobs.w[o], cbp = jobs.w[o + 1u];
	uint x, y, bw = 1u;
	if (jobs.w[o + 5u] != 0u) {
		x = jobs.w[o + 3u] * 16u + k;
		y = jobs.w[o + 4u];
		bw = jobs.w[o + 2u];
	} else if (jobs.w[o + 6u] == 256u) {
		uint p = (k & 0xe7u) | ((k & 0x08u) << 1) | ((k & 0x10u) >> 1);
		x = p & 15u;
		y = p >> 4;
	} else {
		x = k & 7u;
		y = k >> 3;
	}
	return read_raw(cpsm, cbp, bw, x, y);
}
