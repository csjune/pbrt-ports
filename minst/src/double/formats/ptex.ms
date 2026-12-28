use abi.calls as ffi
use abi.records as rec
use numeric.lanes as vec
use std.native as mem

pub fn ptex_open_mem(buf: usize, len_value: i64, out_ptex: usize) -> i32 {
    ffi.lml_ptex_set_global_yield_hook(mem.function(ffi.lml_thread_yield))
    let r: i32 = ffi.lml_ptex_open_mem(buf, len_value, out_ptex)
    return r
}

pub fn ptex_open(path: usize, out_ptex: usize) -> i32 {
    ffi.lml_ptex_set_global_yield_hook(mem.function(ffi.lml_thread_yield))
    let r: i32 = ffi.lml_ptex_open(path, out_ptex)
    return r
}

pub fn ptex_free(ptex: usize) {
    ffi.lml_ptex_free(ptex)
}

pub fn ptex_num_faces(ptex: usize) -> i32 {
    let r: i32 = ffi.lml_ptex_num_faces(ptex)
    return r
}

pub fn ptex_num_channels(ptex: usize) -> i32 {
    let r: i32 = ffi.lml_ptex_num_channels(ptex)
    return r
}

pub fn ptex_mesh_type(ptex: usize) -> i32 {
    let r: i32 = ffi.lml_ptex_mesh_type(ptex)
    return r
}

pub fn ptex_data_type(ptex: usize) -> i32 {
    let r: i32 = ffi.lml_ptex_data_type(ptex)
    return r
}

pub fn ptex_face_resolution(ptex: usize, faceid: i32, out_u: usize, out_v: usize) -> i32 {
    let r: i32 = ffi.lml_ptex_face_resolution(ptex, faceid, out_u, out_v)
    return r
}

fn ptex_face_is_constant(ptex: usize, faceid: i32) -> i32 {
    let r: i32 = ffi.lml_ptex_face_is_constant(ptex, faceid)
    return r
}

fn ptex_f32_to_f64(src: usize, dst: usize, n: i32) {
    if !(n > 0) {
        return
    }
    var i: i32 = 0
    loop {
        let i64_value: i64 = i as u32 as i64
        let v: f32 = mem.load_f32(src + i64_value as usize * 4)
        mem.store_f64(dst + i64_value as usize * 8, v as f64)
        let in_value: i32 = i + 1
        if !(in_value < n) {
            break
        }
        i = in_value
    }
}

pub fn ptex_get_face_constant(ptex: usize, faceid: i32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let stk: usize = mem.stack(256, 4)
    let use_stk: bool = n_chans <= 64
    let bytes: i64 = n_chans as i64 << 2
    var buf: usize = 0
    var heap_ptr: usize = 0
    if use_stk {
        buf = stk
        heap_ptr = 0
    } else {
        let hp: usize = ffi.lml_alloc(bytes)
        if hp == 0 {
            return 0
        }
        buf = hp
        heap_ptr = hp
    }
    let r: i32 = ffi.lml_ptex_get_face_constant(ptex, faceid, first_chan, n_chans, buf)
    if r != 0 {
        ptex_f32_to_f64(buf, out_floats, n_chans)
    }
    if heap_ptr == 0 {
        return r
    }
    ffi.lml_free(heap_ptr)
    return r
}

pub fn ptex_get_pixel(ptex: usize, faceid: i32, u: i32, v: i32, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let stk: usize = mem.stack(256, 4)
    let use_stk: bool = n_chans <= 64
    let bytes: i64 = n_chans as i64 << 2
    var buf: usize = 0
    var heap_ptr: usize = 0
    if use_stk {
        buf = stk
        heap_ptr = 0
    } else {
        let hp: usize = ffi.lml_alloc(bytes)
        if hp == 0 {
            return 0
        }
        buf = hp
        heap_ptr = hp
    }
    let r: i32 = ffi.lml_ptex_get_pixel(ptex, faceid, u, v, first_chan, n_chans, buf)
    if r != 0 {
        ptex_f32_to_f64(buf, out_floats, n_chans)
    }
    if heap_ptr == 0 {
        return r
    }
    ffi.lml_free(heap_ptr)
    return r
}

pub fn ptex_eval_point(ptex: usize, faceid: i32, u: f64, v: f64, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let stk: usize = mem.stack(256, 4)
    let uf: f32 = u as f32
    let vf: f32 = v as f32
    let use_stk: bool = n_chans <= 64
    let bytes: i64 = n_chans as i64 << 2
    var buf: usize = 0
    var heap_ptr: usize = 0
    if use_stk {
        buf = stk
        heap_ptr = 0
    } else {
        let hp: usize = ffi.lml_alloc(bytes)
        if hp == 0 {
            return 0
        }
        buf = hp
        heap_ptr = hp
    }
    let r: i32 = ffi.lml_ptex_eval_point(ptex, faceid, uf, vf, first_chan, n_chans, buf)
    ptex_f32_to_f64(buf, out_floats, n_chans)
    if heap_ptr == 0 {
        return r
    }
    ffi.lml_free(heap_ptr)
    return r
}

pub fn ptex_eval_bilinear(ptex: usize, faceid: i32, u: f64, v: f64, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let stk: usize = mem.stack(256, 4)
    let uf: f32 = u as f32
    let vf: f32 = v as f32
    let use_stk: bool = n_chans <= 64
    let bytes: i64 = n_chans as i64 << 2
    var buf: usize = 0
    var heap_ptr: usize = 0
    if use_stk {
        buf = stk
        heap_ptr = 0
    } else {
        let hp: usize = ffi.lml_alloc(bytes)
        if hp == 0 {
            return 0
        }
        buf = hp
        heap_ptr = hp
    }
    let r: i32 = ffi.lml_ptex_eval_bilinear(ptex, faceid, uf, vf, first_chan, n_chans, buf)
    ptex_f32_to_f64(buf, out_floats, n_chans)
    if heap_ptr == 0 {
        return r
    }
    ffi.lml_free(heap_ptr)
    return r
}

pub fn ptex_eval_filtered(ptex: usize, faceid: i32, u: f64, v: f64, du1: f64, dv1: f64, du2: f64, dv2: f64, first_chan: i32, n_chans: i32, out_floats: usize) -> i32 {
    let stk: usize = mem.stack(256, 4)
    let uf: f32 = u as f32
    let vf: f32 = v as f32
    let d1: f32 = du1 as f32
    let e1: f32 = dv1 as f32
    let d2: f32 = du2 as f32
    let e2: f32 = dv2 as f32
    let use_stk: bool = n_chans <= 64
    let bytes: i64 = n_chans as i64 << 2
    var buf: usize = 0
    var heap_ptr: usize = 0
    if use_stk {
        buf = stk
        heap_ptr = 0
    } else {
        let hp: usize = ffi.lml_alloc(bytes)
        if hp == 0 {
            return 0
        }
        buf = hp
        heap_ptr = hp
    }
    let r: i32 = ffi.lml_ptex_eval_filtered(ptex, faceid, uf, vf, d1, e1, d2, e2, first_chan, n_chans, buf)
    ptex_f32_to_f64(buf, out_floats, n_chans)
    if heap_ptr == 0 {
        return r
    }
    ffi.lml_free(heap_ptr)
    return r
}

pub fn ptex_eval_rgb(ptex: usize, faceid: i32, u: f64, v: f64, du1: f64, dv1: f64, du2: f64, dv2: f64) -> rec.Vec3f {
    let rf: rec.F32F32F32Result = ffi.lml_ptex_eval_rgb(ptex, faceid, u as f32, v as f32, du1 as f32, dv1 as f32, du2 as f32, dv2 as f32)
    let v0: rec.Vec3f = rec.Vec3f { x: rf.a as f64, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, rf.b as f64)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, rf.c as f64)
    return v2
}

pub fn ptex_eval_scalar(ptex: usize, faceid: i32, u: f64, v: f64, du1: f64, dv1: f64, du2: f64, dv2: f64) -> f64 {
    let rf: f32 = ffi.lml_ptex_eval_scalar(ptex, faceid, u as f32, v as f32, du1 as f32, dv1 as f32, du2 as f32, dv2 as f32)
    return rf as f64
}
