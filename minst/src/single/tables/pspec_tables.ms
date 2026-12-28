use std.native as mem

// Read-only constants for the accompanying command-line tool.
fn embedded_pspec() -> usize {
    return mem.embed("../../assets/single_pspec.bin", 64)
}

pub fn c_zperms() -> usize {
    return embedded_pspec()
}

pub fn cwd_count() -> usize {
    return mem.static_zero(4, 4)
}

pub fn cwd_files() -> usize {
    return mem.static_zero(8, 8)
}

pub fn cwd_init() -> usize {
    return mem.static_zero(4, 4)
}

pub fn cwd_offset() -> usize {
    return mem.static_zero(4, 4)
}

pub fn s_usage_3() -> usize {
    return mem.literal("usage: pspec <sampler> [<options...>]\n\nWhere <sampler> is one of:\n    cwd.pts:         Each file named \"pts-*\" in the current directory is read to\n                     find the sample values for a single point set. Files are\n                     plain text and should just be whitespace-separated sample\n                     values between 0 and 1.\n    grid:            A regular grid of sample points, with floor(sqrt(npoints))\n                     samples.\n    halton:          The first two dimensions of the Halton sequence.\n    halton.owen:     The first two dimensions of the Halton sequence, randomized\n                     with Owen scrambling.\n    halton.permutedigits:\n                     The first two dimensions of the Halton sequence, randomized\n                     using random digit permutations.\n    independent:     Independent uniform random samples.\n    lhs:             Latin hypercube sampling.\n    pmj02bn:         Progressive multi-jittered (0,2) blue noise points.\n    sobol:           The first two dimensions of the Sobol' sequence.\n    sobol.fastowen:  The first two dimensions of the Sobol' sequence, randomized\n                     using a fast hashing approach.\n    sobol.owen:      The first two dimensions of the Sobol' sequence, randomized\n                     using Owen scrambling.\n    sobol.permutedigits:\n                     The first two dimensions of the Sobol' sequence, randomized\n                     with bitwise permutations.\n    sobol.z:         Randomized Morton z-curve Sobol' (ZSobolSampler).\n    stdin.binary:    Sample values read from stdin as binary 32-bit floats.\n    stdin.dat:       Sample values read from stdin as plain text numbers.\n    stratified:      A grid of stratified sample points.\n\nOptions:\n  --npoints <n>        Number of sample points per set. (Default: 1024).\n  --nsets <n>          Number of independent sets. (Default: 4).\n  --outbase <name>     Base filename for saving output (.exr and .txt).\n  --resolution <res>   Resolution of power spectrum image. (Default: 1500).\n\n")
}

pub fn stdin_init() -> usize {
    return mem.static_zero(4, 4)
}

pub fn stdin_reader() -> usize {
    return mem.static_zero(32, 8)
}
