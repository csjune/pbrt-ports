use std.native as mem

// Read-only constants for the accompanying command-line tool.
fn embedded_cyhair2pbrt() -> usize {
    return mem.embed("../../assets/single_cyhair2pbrt.bin", 64)
}

pub fn c_to_c2_b() -> usize {
    return embedded_cyhair2pbrt()
}

pub fn c_to_c2_b0() -> usize {
    return embedded_cyhair2pbrt() + 64
}

pub fn c_to_c2_b1() -> usize {
    return embedded_cyhair2pbrt() + 128
}
