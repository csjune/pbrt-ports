// SPDX-License-Identifier: Apache-2.0
// Boundary points and normalizations independent of any sampler.
pub fn check_six_functions() -> bool {
    let ctx = mem.stack(CONTEXT_SIZE, 8)
    setup(ctx, 0)
    if evaluate(ctx, 0.5, 0.0) != 0.0 || evaluate(ctx, 0.25, 0.0) != 2.0 {
        return false
    }
    setup(ctx, 1)
    if evaluate(ctx, 0.25, 0.75) != 0.0 || evaluate(ctx, 0.25, 0.5) != 2.0 {
        return false
    }
    setup(ctx, 2)
    let center = evaluate(ctx, 0.5, 0.5)
    if evaluate(ctx, 0.0, 0.5) != 0.0 || center < 1.2732394 || center > 1.2732397 {
        return false
    }
    setup(ctx, 3)
    if evaluate(ctx, 0.125, 0.25) != 2.0 || evaluate(ctx, 0.125, 0.125) != 0.0 {
        return false
    }
    setup(ctx, 4)
    let rotated = evaluate(ctx, 0.5, 0.5)
    if rotated < 1.9998625 || rotated > 1.999863 {
        return false
    }
    setup(ctx, 5)
    let peak = evaluate(ctx, 0.5, 0.5)
    return peak > 2.795042 && peak < 2.795044 && evaluate(ctx, 0.25, 0.5) == evaluate(ctx, 0.5, 0.75)
}

pub fn check_mean_squared_error() -> bool {
    let sums = mem.stack(32, 8)
    mem.store_f64(sums, 3.0)
    mem.store_f64(sums + 8, 2.0)
    mem.store_f64(sums + 16, 1.0)
    mem.store_f64(sums + 24, 2.0)
    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    // Only two samples were taken. Four is the label in the report.
    let valid = append_error(buf, sums, 4, 2, 4) && mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH) == 8 &&
    ffi.lml_str_eq(mem.load_usize(buf + layout.LML_BYTE_BUF_DATA), mem.literal("4 0.125\n")) != 0
    ffi.lml_buf_free(buf)
    return valid
}
