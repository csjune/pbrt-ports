use std.native as mem

// Read-only constants for the accompanying command-line tool.
fn embedded_plytool() -> usize {
    return mem.embed("../../assets/single_plytool.bin", 64)
}

pub fn c_pow10_d() -> usize {
    return embedded_plytool()
}

pub fn c_pow10_i() -> usize {
    return embedded_plytool() + 184
}

pub fn c_steps() -> usize {
    return embedded_plytool() + 264
}
