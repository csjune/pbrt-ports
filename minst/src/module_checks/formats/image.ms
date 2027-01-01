// SPDX-License-Identifier: Apache-2.0
pub fn check_bilerp_channels() -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if image_init(img, 2, 2, 3, 2, 0) == 0 {
        return false
    }
    for y in 0..2 {
        for x in 0..2 {
            let corner = (2 * y + x) as i32
            let p = mem.load_usize(img + layout.LML_IMAGE_PIXELS) + corner as usize * 12
            mem.store_f32(p, corner as f32)
            mem.store_f32(p + 4, (8 - 2 * corner) as f32)
            mem.store_f32(p + 8, if corner == 3 { 1.0 } else { 0.0 })
        }
    }
    // (1/4,3/4) in texel coordinates gives weights 3,1,9,3 over 16.
    let r = image_bilerp(img, 0.375, 0.625, 0, 3)
    let g = image_bilerp_channel(img, 0.375, 0.625, 1, 3)
    let b = image_bilerp_channel(img, 0.375, 0.625, 2, 3)
    let rgb = image_io.image_bilerp_rgb(img, 0.375, 0.625, 3)
    let finite = image_has_nonfinite(img) == 0
    image_free(img)
    return finite && r == 1.75 && g == 4.5 && b == 0.1875 && rgb.x == r && rgb.y == g && rgb.z == b
}

pub fn check_filmic_fit() -> bool {
    let unit = aces_filmic_fit(1.0)
    return aces_filmic_fit(-0.5) == 0.0 && aces_filmic_fit(0.0) == 0.0 &&
    unit > 0.8037973 && unit < 0.8037976 && aces_filmic_fit(16.0) == 1.0 && aces_filmic_fit(1024.0) == 1.0
}

pub fn check_dwa_dc() -> bool {
    // OpenEXR's DctA is 0x3eb504fa. Round (4 * DctA) * DctA to binary32.
    let block = mem.stack(256, 32)
    for omitted in 0..8 {
        mem.fill(block, 0, 256)
        mem.store_f32(block, 4.0)
        exr_dwa_idct8x8_inplace(block, omitted as i32)
        for i in 0..64 {
            let value = mem.load_f32(block + i as usize * 4)
            if value != mem.f32_from_bits(0x3f00000a) {
                return false
            }
        }
    }
    return true
}

fn triangle_fields(mesh: usize) -> bool {
    let p = mem.load_usize(mesh + layout.PBRT_TRI_MESH_DATA_POSITIONS)
    let n = mem.load_usize(mesh + layout.PBRT_TRI_MESH_DATA_NORMALS)
    let uv = mem.load_usize(mesh + layout.PBRT_TRI_MESH_DATA_UV)
    let index = mem.load_usize(mesh + layout.PBRT_TRI_MESH_DATA_INDICES)
    if mem.load_i32(mesh) != 3 || mem.load_i32(mesh + layout.PBRT_TRI_MESH_DATA_N_TRIS) != 1 || p == 0 || n == 0 || uv == 0 || index == 0 {
        return false
    }
    return codec.read_vec3f(p + layout.VEC3F_SIZE).x == 2.0 && codec.read_vec3f(p + 2 * layout.VEC3F_SIZE).y == 3.0 &&
    codec.read_vec3f(n).z == -1.0 && codec.read_vec2f(uv + 2 * layout.VEC2F_SIZE).y == 0.75 &&
    mem.load_i32(index) == 2 && mem.load_i32(index + 4) == 0 && mem.load_i32(index + 8) == 1
}

pub fn check_ply_channels() -> bool {
    let source = mem.literal("ply\nformat ascii 1.0\nelement vertex 3\nproperty float v\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float u\nproperty float x\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 2 0 0 -1 0 0\n0 0 2 0 0 -1 1 2\n0.75 3 2 0 0 -1 0 0\n3 2 0 1\n")
    let path = mem.literal("build/test_tmp/attributes.ply")
    let mesh = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    if ply_read_buf(source, ffi.lml_str_len(source) as i64, mesh) == 0 {
        return false
    }
    var valid = triangle_fields(mesh) && ply_write_file(path, mesh) != 0
    ply_free(mesh)
    if valid {
        valid = ply_read_file(path, mesh) != 0
        if valid {
            valid = triangle_fields(mesh)
            ply_free(mesh)
        }
    }
    ffi.lml_fs_remove(path)
    return valid
}
