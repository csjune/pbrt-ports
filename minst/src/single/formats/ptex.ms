use abi.calls as ffi
use abi.records as rec
use std.native as mem

pub fn ptex_open_mem(buf: usize, len_value: i64, out_ptex: usize) -> i32 {
    ffi.lml_ptex_set_global_yield_hook(mem.function(ffi.lml_thread_yield))
    let result: i32 = ffi.lml_ptex_open_mem(buf, len_value, out_ptex)
    return result
}

pub fn ptex_open(path: usize, out_ptex: usize) -> i32 {
    ffi.lml_ptex_set_global_yield_hook(mem.function(ffi.lml_thread_yield))
    let result: i32 = ffi.lml_ptex_open(path, out_ptex)
    return result
}

pub fn ptex_free(ptex: usize) {
    ffi.lml_ptex_free(ptex)
}

pub fn ptex_num_faces(ptex: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_num_faces(ptex)
    return result
}

pub fn ptex_num_channels(ptex: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_num_channels(ptex)
    return result
}

pub fn ptex_mesh_type(ptex: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_mesh_type(ptex)
    return result
}

pub fn ptex_data_type(ptex: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_data_type(ptex)
    return result
}

pub fn ptex_face_resolution(ptex: usize, faceid: i32, out_u: usize, out_v: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_face_resolution(ptex, faceid, out_u, out_v)
    return result
}

fn ptex_face_is_constant(ptex: usize, faceid: i32) -> i32 {
    let result: i32 = ffi.lml_ptex_face_is_constant(ptex, faceid)
    return result
}

pub fn ptex_get_face_constant(ptex: usize, faceid: i32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_get_face_constant(ptex, faceid, first_chan, n_chans, out_floats)
    return result
}

pub fn ptex_get_pixel(ptex: usize, faceid: i32, u: i32, v: i32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_get_pixel(ptex, faceid, u, v, first_chan, n_chans, out_floats)
    return result
}

pub fn ptex_eval_point(ptex: usize, faceid: i32, u: f32, v: f32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_eval_point(ptex, faceid, u, v, first_chan, n_chans, out_floats)
    return result
}

pub fn ptex_eval_bilinear(ptex: usize, faceid: i32, u_in: f32, v_in: f32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_eval_bilinear(ptex, faceid, u_in, v_in, first_chan, n_chans, out_floats)
    return result
}

pub fn ptex_eval_filtered(ptex: usize, faceid: i32, u: f32, v: f32, du1: f32, dv1: f32, du2: f32, dv2: f32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let result: i32 = ffi.lml_ptex_eval_filtered(ptex, faceid, u, v, du1, dv1, du2, dv2, first_chan, n_chans, out_floats)
    return result
}

pub fn ptex_eval_rgb(ptex: usize, faceid: i32, u: f32, v: f32, du1: f32, dv1: f32, du2: f32, dv2: f32) -> rec.Vec3f {
    let result: rec.Vec3f = ffi.lml_ptex_eval_rgb(ptex, faceid, u, v, du1, dv1, du2, dv2)
    return result
}

pub fn ptex_eval_scalar(ptex: usize, faceid: i32, u: f32, v: f32, du1: f32, dv1: f32, du2: f32, dv2: f32) -> f32 {
    let result: f32 = ffi.lml_ptex_eval_scalar(ptex, faceid, u, v, du1, dv1, du2, dv2)
    return result
}
