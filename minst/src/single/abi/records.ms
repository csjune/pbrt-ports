// Plain values used by the CPU renderer and native math packages.
pub type AddrAddrAddrResult {
    pub a: usize
    pub b: usize
    pub c: usize
}

pub fn zero_addr_addr_addr_result() -> AddrAddrAddrResult {
    return AddrAddrAddrResult { a: 0, b: 0, c: 0 }
}

pub type AddrArray3 {
    pub item0: usize
    pub item1: usize
    pub item2: usize
}

pub fn zero_addr_array3() -> AddrArray3 {
    return AddrArray3 { item0: 0, item1: 0, item2: 0 }
}

pub type AddrFlagResult {
    pub value: usize
    pub flag: bool
}

pub fn zero_addr_flag_result() -> AddrFlagResult {
    return AddrFlagResult { value: 0, flag: false }
}

pub type BDPTVertex {
    pub kind: i32
    pub delta: i32
    pub time: f32
    pub ortho_area: f32
    pub beta: F32x4
    pub pdf_forward: f32
    pub pdf_reverse: f32
    pub position: Vec3f
    pub position_error: Vec3f
    pub wo: Vec3f
    pub geometric_normal: Vec3f
    pub shading_normal: Vec3f
    pub dpdu: Vec3f
    pub uv: Vec2f
    pub material_id: i32
    pub light_id: i32
    pub on_surface: i32
    pub is_infinite: i32
    pub regularize: i32
    pub triangle: i32
    pub texture_differentials: TextureDiffs
}

pub fn zero_bdptvertex() -> BDPTVertex {
    return BDPTVertex { kind: 0, delta: 0, time: 0.0, ortho_area: 0.0, beta: zero_f32x4(), pdf_forward: 0.0, pdf_reverse: 0.0, position: zero_vec3f(), position_error: zero_vec3f(), wo: zero_vec3f(), geometric_normal: zero_vec3f(), shading_normal: zero_vec3f(), dpdu: zero_vec3f(), uv: zero_vec2f(), material_id: 0, light_id: 0, on_surface: 0, is_infinite: 0, regularize: 0, triangle: 0, texture_differentials: zero_texture_diffs() }
}

pub type BSDFSample {
    pub f: F32x4
    pub wi: Vec3f
    pub pdf: f32
    pub flags: i32
    pub eta: f32
}

pub fn zero_bsdfsample() -> BSDFSample {
    return BSDFSample { f: zero_f32x4(), wi: zero_vec3f(), pdf: 0.0, flags: 0, eta: 0.0 }
}

pub type BVHPrimRef {
    pub mesh_id: i32
    pub triangle_id: i32
}

pub fn zero_bvhprim_ref() -> BVHPrimRef {
    return BVHPrimRef { mesh_id: 0, triangle_id: 0 }
}

pub type BilinearPatchData {
    pub p00: Vec3f
    pub p01: Vec3f
    pub p10: Vec3f
    pub p11: Vec3f
    pub n00: Vec3f
    pub n01: Vec3f
    pub n10: Vec3f
    pub n11: Vec3f
    pub uv00: Vec2f
    pub uv01: Vec2f
    pub uv10: Vec2f
    pub uv11: Vec2f
    pub has_normals: i32
    pub has_uv: i32
    pub distribution: usize
}

pub fn zero_bilinear_patch_data() -> BilinearPatchData {
    return BilinearPatchData { p00: zero_vec3f(), p01: zero_vec3f(), p10: zero_vec3f(), p11: zero_vec3f(), n00: zero_vec3f(), n01: zero_vec3f(), n10: zero_vec3f(), n11: zero_vec3f(), uv00: zero_vec2f(), uv01: zero_vec2f(), uv10: zero_vec2f(), uv11: zero_vec2f(), has_normals: 0, has_uv: 0, distribution: 0 }
}

pub type Bounds2f {
    pub x_min: f32
    pub y_min: f32
    pub x_max: f32
    pub y_max: f32
}

pub fn zero_bounds2f() -> Bounds2f {
    return Bounds2f { x_min: 0.0, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
}

pub type Bounds3f {
    pub lo: Vec3f
    pub hi: Vec3f
}

pub fn zero_bounds3f() -> Bounds3f {
    return Bounds3f { lo: zero_vec3f(), hi: zero_vec3f() }
}

pub type Bucket {
    pub sum: f64
    pub weight: f64
    pub splat: f64
}

pub fn zero_bucket() -> Bucket {
    return Bucket { sum: 0.0, weight: 0.0, splat: 0.0 }
}

pub type ByteArray13 {
    pub item0: u8
    pub item1: u8
    pub item2: u8
    pub item3: u8
    pub item4: u8
    pub item5: u8
    pub item6: u8
    pub item7: u8
    pub item8: u8
    pub item9: u8
    pub item10: u8
    pub item11: u8
    pub item12: u8
}

pub fn zero_byte_array13() -> ByteArray13 {
    return ByteArray13 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0, item6: 0, item7: 0, item8: 0, item9: 0, item10: 0, item11: 0, item12: 0 }
}

pub type ByteArray16 {
    pub item0: u8
    pub item1: u8
    pub item2: u8
    pub item3: u8
    pub item4: u8
    pub item5: u8
    pub item6: u8
    pub item7: u8
    pub item8: u8
    pub item9: u8
    pub item10: u8
    pub item11: u8
    pub item12: u8
    pub item13: u8
    pub item14: u8
    pub item15: u8
}

pub fn zero_byte_array16() -> ByteArray16 {
    return ByteArray16 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0, item6: 0, item7: 0, item8: 0, item9: 0, item10: 0, item11: 0, item12: 0, item13: 0, item14: 0, item15: 0 }
}

pub type ByteArray4 {
    pub item0: u8
    pub item1: u8
    pub item2: u8
    pub item3: u8
}

pub fn zero_byte_array4() -> ByteArray4 {
    return ByteArray4 { item0: 0, item1: 0, item2: 0, item3: 0 }
}

pub type ByteArray64 {
    pub item0: u8
    pub item1: u8
    pub item2: u8
    pub item3: u8
    pub item4: u8
    pub item5: u8
    pub item6: u8
    pub item7: u8
    pub item8: u8
    pub item9: u8
    pub item10: u8
    pub item11: u8
    pub item12: u8
    pub item13: u8
    pub item14: u8
    pub item15: u8
    pub item16: u8
    pub item17: u8
    pub item18: u8
    pub item19: u8
    pub item20: u8
    pub item21: u8
    pub item22: u8
    pub item23: u8
    pub item24: u8
    pub item25: u8
    pub item26: u8
    pub item27: u8
    pub item28: u8
    pub item29: u8
    pub item30: u8
    pub item31: u8
    pub item32: u8
    pub item33: u8
    pub item34: u8
    pub item35: u8
    pub item36: u8
    pub item37: u8
    pub item38: u8
    pub item39: u8
    pub item40: u8
    pub item41: u8
    pub item42: u8
    pub item43: u8
    pub item44: u8
    pub item45: u8
    pub item46: u8
    pub item47: u8
    pub item48: u8
    pub item49: u8
    pub item50: u8
    pub item51: u8
    pub item52: u8
    pub item53: u8
    pub item54: u8
    pub item55: u8
    pub item56: u8
    pub item57: u8
    pub item58: u8
    pub item59: u8
    pub item60: u8
    pub item61: u8
    pub item62: u8
    pub item63: u8
}

pub fn zero_byte_array64() -> ByteArray64 {
    return ByteArray64 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0, item6: 0, item7: 0, item8: 0, item9: 0, item10: 0, item11: 0, item12: 0, item13: 0, item14: 0, item15: 0, item16: 0, item17: 0, item18: 0, item19: 0, item20: 0, item21: 0, item22: 0, item23: 0, item24: 0, item25: 0, item26: 0, item27: 0, item28: 0, item29: 0, item30: 0, item31: 0, item32: 0, item33: 0, item34: 0, item35: 0, item36: 0, item37: 0, item38: 0, item39: 0, item40: 0, item41: 0, item42: 0, item43: 0, item44: 0, item45: 0, item46: 0, item47: 0, item48: 0, item49: 0, item50: 0, item51: 0, item52: 0, item53: 0, item54: 0, item55: 0, item56: 0, item57: 0, item58: 0, item59: 0, item60: 0, item61: 0, item62: 0, item63: 0 }
}

pub type Bytex8 {
    pub lane0: u8
    pub lane1: u8
    pub lane2: u8
    pub lane3: u8
    pub lane4: u8
    pub lane5: u8
    pub lane6: u8
    pub lane7: u8
}

pub fn zero_bytex8() -> Bytex8 {
    return Bytex8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
}

pub type Bytex8Array2 {
    pub item0: Bytex8
    pub item1: Bytex8
}

pub fn zero_bytex8_array2() -> Bytex8Array2 {
    return Bytex8Array2 { item0: zero_bytex8(), item1: zero_bytex8() }
}

pub type CameraSample {
    pub offset: Vec2f
    pub weight: f32
    pub time: f32
    pub lens: Vec2f
}

pub fn zero_camera_sample() -> CameraSample {
    return CameraSample { offset: zero_vec2f(), weight: 0.0, time: 0.0, lens: zero_vec2f() }
}

pub type CwdListCtx {
    pub entries: usize
    pub count: i32
    pub capacity: i32
    pub out_of_memory: i32
}

pub fn zero_cwd_list_ctx() -> CwdListCtx {
    return CwdListCtx { entries: 0, count: 0, capacity: 0, out_of_memory: 0 }
}

pub type CyHair {
    pub segments: usize
    pub points: usize
    pub thicknesses: usize
    pub transparencies: usize
    pub colors: usize
    pub strand_offsets: usize
    pub flags: i32
    pub num_strands: i32
    pub total_points: i32
    pub default_segments: i32
    pub default_thickness: f32
}

pub fn zero_cy_hair() -> CyHair {
    return CyHair { segments: 0, points: 0, thicknesses: 0, transparencies: 0, colors: 0, strand_offsets: 0, flags: 0, num_strands: 0, total_points: 0, default_segments: 0, default_thickness: 0.0 }
}

pub type DirectionCone {
    pub axis: Vec3f
    pub cos_theta: f32
}

pub fn zero_direction_cone() -> DirectionCone {
    return DirectionCone { axis: zero_vec3f(), cos_theta: 0.0 }
}

pub type F32Array12 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
    pub item4: f32
    pub item5: f32
    pub item6: f32
    pub item7: f32
    pub item8: f32
    pub item9: f32
    pub item10: f32
    pub item11: f32
}

pub fn zero_f32_array12() -> F32Array12 {
    return F32Array12 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0, item4: 0.0, item5: 0.0, item6: 0.0, item7: 0.0, item8: 0.0, item9: 0.0, item10: 0.0, item11: 0.0 }
}

pub type F32Array13 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
    pub item4: f32
    pub item5: f32
    pub item6: f32
    pub item7: f32
    pub item8: f32
    pub item9: f32
    pub item10: f32
    pub item11: f32
    pub item12: f32
}

pub fn zero_f32_array13() -> F32Array13 {
    return F32Array13 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0, item4: 0.0, item5: 0.0, item6: 0.0, item7: 0.0, item8: 0.0, item9: 0.0, item10: 0.0, item11: 0.0, item12: 0.0 }
}

pub type F32Array2 {
    pub item0: f32
    pub item1: f32
}

pub fn zero_f32_array2() -> F32Array2 {
    return F32Array2 { item0: 0.0, item1: 0.0 }
}

pub type F32Array3 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
}

pub fn zero_f32_array3() -> F32Array3 {
    return F32Array3 { item0: 0.0, item1: 0.0, item2: 0.0 }
}

pub type F32Array4 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
}

pub fn zero_f32_array4() -> F32Array4 {
    return F32Array4 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0 }
}

pub type F32Array6 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
    pub item4: f32
    pub item5: f32
}

pub fn zero_f32_array6() -> F32Array6 {
    return F32Array6 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0, item4: 0.0, item5: 0.0 }
}

pub type F32Array8 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
    pub item4: f32
    pub item5: f32
    pub item6: f32
    pub item7: f32
}

pub fn zero_f32_array8() -> F32Array8 {
    return F32Array8 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0, item4: 0.0, item5: 0.0, item6: 0.0, item7: 0.0 }
}

pub type F32Array9 {
    pub item0: f32
    pub item1: f32
    pub item2: f32
    pub item3: f32
    pub item4: f32
    pub item5: f32
    pub item6: f32
    pub item7: f32
    pub item8: f32
}

pub fn zero_f32_array9() -> F32Array9 {
    return F32Array9 { item0: 0.0, item1: 0.0, item2: 0.0, item3: 0.0, item4: 0.0, item5: 0.0, item6: 0.0, item7: 0.0, item8: 0.0 }
}

pub type F32F32F32Result {
    pub a: f32
    pub b: f32
    pub c: f32
}

pub fn zero_f32_f32_f32_result() -> F32F32F32Result {
    return F32F32F32Result { a: 0.0, b: 0.0, c: 0.0 }
}

pub type F32F32Result {
    pub a: f32
    pub b: f32
}

pub fn zero_f32_f32_result() -> F32F32Result {
    return F32F32Result { a: 0.0, b: 0.0 }
}

pub type F32I64Result {
    pub a: f32
    pub b: i64
}

pub fn zero_f32_i64_result() -> F32I64Result {
    return F32I64Result { a: 0.0, b: 0 }
}

pub type F32x2 {
    pub x: f32
    pub y: f32
}

pub fn zero_f32x2() -> F32x2 {
    return F32x2 { x: 0.0, y: 0.0 }
}

pub type F32x3 {
    pub x: f32
    pub y: f32
    pub z: f32
}

pub fn zero_f32x3() -> F32x3 {
    return F32x3 { x: 0.0, y: 0.0, z: 0.0 }
}

pub type F32x4 {
    pub x: f32
    pub y: f32
    pub z: f32
    pub w: f32
}

pub fn zero_f32x4() -> F32x4 {
    return F32x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
}

pub type F32x4Array4 {
    pub item0: F32x4
    pub item1: F32x4
    pub item2: F32x4
    pub item3: F32x4
}

pub fn zero_f32x4_array4() -> F32x4Array4 {
    return F32x4Array4 { item0: zero_f32x4(), item1: zero_f32x4(), item2: zero_f32x4(), item3: zero_f32x4() }
}

pub type F32x8 {
    pub lane0: f32
    pub lane1: f32
    pub lane2: f32
    pub lane3: f32
    pub lane4: f32
    pub lane5: f32
    pub lane6: f32
    pub lane7: f32
}

pub fn zero_f32x8() -> F32x8 {
    return F32x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
}

pub type F64Array3 {
    pub item0: f64
    pub item1: f64
    pub item2: f64
}

pub fn zero_f64_array3() -> F64Array3 {
    return F64Array3 { item0: 0.0, item1: 0.0, item2: 0.0 }
}

pub type F64F64F64Result {
    pub a: f64
    pub b: f64
    pub c: f64
}

pub fn zero_f64_f64_f64_result() -> F64F64F64Result {
    return F64F64F64Result { a: 0.0, b: 0.0, c: 0.0 }
}

pub type F64x4 {
    pub x: f64
    pub y: f64
    pub z: f64
    pub w: f64
}

pub fn zero_f64x4() -> F64x4 {
    return F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
}

pub type FilmOptions {
    pub white_balance: f32
    pub color_space: usize
    pub n_buckets: i32
    pub wavelength_min: f32
    pub wavelength_max: f32
}

pub fn zero_film_options() -> FilmOptions {
    return FilmOptions { white_balance: 0.0, color_space: 0, n_buckets: 0, wavelength_min: 0.0, wavelength_max: 0.0 }
}

pub type Flagx12 {
    pub lane0: bool
    pub lane1: bool
    pub lane2: bool
    pub lane3: bool
    pub lane4: bool
    pub lane5: bool
    pub lane6: bool
    pub lane7: bool
    pub lane8: bool
    pub lane9: bool
    pub lane10: bool
    pub lane11: bool
}

pub fn zero_flagx12() -> Flagx12 {
    return Flagx12 { lane0: false, lane1: false, lane2: false, lane3: false, lane4: false, lane5: false, lane6: false, lane7: false, lane8: false, lane9: false, lane10: false, lane11: false }
}

pub type Flagx2 {
    pub x: bool
    pub y: bool
}

pub fn zero_flagx2() -> Flagx2 {
    return Flagx2 { x: false, y: false }
}

pub type Flagx4 {
    pub x: bool
    pub y: bool
    pub z: bool
    pub w: bool
}

pub fn zero_flagx4() -> Flagx4 {
    return Flagx4 { x: false, y: false, z: false, w: false }
}

pub type Flagx8 {
    pub lane0: bool
    pub lane1: bool
    pub lane2: bool
    pub lane3: bool
    pub lane4: bool
    pub lane5: bool
    pub lane6: bool
    pub lane7: bool
}

pub fn zero_flagx8() -> Flagx8 {
    return Flagx8 { lane0: false, lane1: false, lane2: false, lane3: false, lane4: false, lane5: false, lane6: false, lane7: false }
}

pub type Frame {
    pub x: Vec3f
    pub y: Vec3f
    pub z: Vec3f
}

pub fn zero_frame() -> Frame {
    return Frame { x: zero_vec3f(), y: zero_vec3f(), z: zero_vec3f() }
}

pub type GPixel {
    pub weight: f64
    pub albedo: F64Array3
    pub geometry: F32Array13
    pub samples: i64
    pub mean: F32Array3
    pub s: F32Array3
}

pub fn zero_gpixel() -> GPixel {
    return GPixel { weight: 0.0, albedo: zero_f64_array3(), geometry: zero_f32_array13(), samples: 0, mean: zero_f32_array3(), s: zero_f32_array3() }
}

pub type I16Array8 {
    pub item0: i16
    pub item1: i16
    pub item2: i16
    pub item3: i16
    pub item4: i16
    pub item5: i16
    pub item6: i16
    pub item7: i16
}

pub fn zero_i16_array8() -> I16Array8 {
    return I16Array8 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0, item6: 0, item7: 0 }
}

pub type I16x8 {
    pub lane0: i16
    pub lane1: i16
    pub lane2: i16
    pub lane3: i16
    pub lane4: i16
    pub lane5: i16
    pub lane6: i16
    pub lane7: i16
}

pub fn zero_i16x8() -> I16x8 {
    return I16x8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
}

pub type I32Array3 {
    pub item0: i32
    pub item1: i32
    pub item2: i32
}

pub fn zero_i32_array3() -> I32Array3 {
    return I32Array3 { item0: 0, item1: 0, item2: 0 }
}

pub type I32Array4 {
    pub item0: i32
    pub item1: i32
    pub item2: i32
    pub item3: i32
}

pub fn zero_i32_array4() -> I32Array4 {
    return I32Array4 { item0: 0, item1: 0, item2: 0, item3: 0 }
}

pub type I32Array6 {
    pub item0: i32
    pub item1: i32
    pub item2: i32
    pub item3: i32
    pub item4: i32
    pub item5: i32
}

pub fn zero_i32_array6() -> I32Array6 {
    return I32Array6 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0 }
}

pub type I32Array8 {
    pub item0: i32
    pub item1: i32
    pub item2: i32
    pub item3: i32
    pub item4: i32
    pub item5: i32
    pub item6: i32
    pub item7: i32
}

pub fn zero_i32_array8() -> I32Array8 {
    return I32Array8 { item0: 0, item1: 0, item2: 0, item3: 0, item4: 0, item5: 0, item6: 0, item7: 0 }
}

pub type I32F32Result {
    pub a: i32
    pub b: f32
}

pub fn zero_i32_f32_result() -> I32F32Result {
    return I32F32Result { a: 0, b: 0.0 }
}

pub type I32FlagResult {
    pub value: i32
    pub flag: bool
}

pub fn zero_i32_flag_result() -> I32FlagResult {
    return I32FlagResult { value: 0, flag: false }
}

pub type I32I32F32Result {
    pub a: i32
    pub b: i32
    pub c: f32
}

pub fn zero_i32_i32_f32_result() -> I32I32F32Result {
    return I32I32F32Result { a: 0, b: 0, c: 0.0 }
}

pub type I32I32F32ResultArray2 {
    pub item0: I32I32F32Result
    pub item1: I32I32F32Result
}

pub fn zero_i32_i32_f32_result_array2() -> I32I32F32ResultArray2 {
    return I32I32F32ResultArray2 { item0: zero_i32_i32_f32_result(), item1: zero_i32_i32_f32_result() }
}

pub type I32I32Result {
    pub a: i32
    pub b: i32
}

pub fn zero_i32_i32_result() -> I32I32Result {
    return I32I32Result { a: 0, b: 0 }
}

pub type I32x12 {
    pub lane0: i32
    pub lane1: i32
    pub lane2: i32
    pub lane3: i32
    pub lane4: i32
    pub lane5: i32
    pub lane6: i32
    pub lane7: i32
    pub lane8: i32
    pub lane9: i32
    pub lane10: i32
    pub lane11: i32
}

pub fn zero_i32x12() -> I32x12 {
    return I32x12 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0, lane8: 0, lane9: 0, lane10: 0, lane11: 0 }
}

pub type I32x2 {
    pub x: i32
    pub y: i32
}

pub fn zero_i32x2() -> I32x2 {
    return I32x2 { x: 0, y: 0 }
}

pub type I32x4 {
    pub x: i32
    pub y: i32
    pub z: i32
    pub w: i32
}

pub fn zero_i32x4() -> I32x4 {
    return I32x4 { x: 0, y: 0, z: 0, w: 0 }
}

pub type I32x8 {
    pub lane0: i32
    pub lane1: i32
    pub lane2: i32
    pub lane3: i32
    pub lane4: i32
    pub lane5: i32
    pub lane6: i32
    pub lane7: i32
}

pub fn zero_i32x8() -> I32x8 {
    return I32x8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
}

pub type I64F32I32Result {
    pub a: i64
    pub b: f32
    pub c: i32
}

pub fn zero_i64_f32_i32_result() -> I64F32I32Result {
    return I64F32I32Result { a: 0, b: 0.0, c: 0 }
}

pub type I64FlagResult {
    pub value: i64
    pub flag: bool
}

pub fn zero_i64_flag_result() -> I64FlagResult {
    return I64FlagResult { value: 0, flag: false }
}

pub type I64I32I32Result {
    pub a: i64
    pub b: i32
    pub c: i32
}

pub fn zero_i64_i32_i32_result() -> I64I32I32Result {
    return I64I32I32Result { a: 0, b: 0, c: 0 }
}

pub type ImageCoordinates {
    pub u: f32
    pub v: f32
    pub dudx: f32
    pub dvdx: f32
    pub dudy: f32
    pub dvdy: f32
}

pub fn zero_image_coordinates() -> ImageCoordinates {
    return ImageCoordinates { u: 0.0, v: 0.0, dudx: 0.0, dvdx: 0.0, dudy: 0.0, dvdy: 0.0 }
}

pub type ImgMeta {
    pub cs_id: i32
    pub has_full_res: i32
    pub full_w: i32
    pub full_h: i32
    pub has_pixel_bounds: i32
    pub xmin: i32
    pub ymin: i32
    pub xmax_excl: i32
    pub ymax_excl: i32
    pub has_render_time: i32
    pub render_time: f32
    pub has_spp: i32
    pub spp: i32
    pub has_mse: i32
    pub mse: f32
    pub custom_chroma: F32Array8
    pub transforms: i32
    pub world_to_camera: SquareMatrix4
    pub world_to_ndc: SquareMatrix4
}

pub fn zero_img_meta() -> ImgMeta {
    return ImgMeta { cs_id: 0, has_full_res: 0, full_w: 0, full_h: 0, has_pixel_bounds: 0, xmin: 0, ymin: 0, xmax_excl: 0, ymax_excl: 0, has_render_time: 0, render_time: 0.0, has_spp: 0, spp: 0, has_mse: 0, mse: 0.0, custom_chroma: zero_f32_array8(), transforms: 0, world_to_camera: zero_square_matrix4(), world_to_ndc: zero_square_matrix4() }
}

pub type Interval {
    pub lo: f32
    pub hi: f32
}

pub fn zero_interval() -> Interval {
    return Interval { lo: 0.0, hi: 0.0 }
}

pub type LBPrim {
    pub index: i32
    pub bounds: LightBounds
}

pub fn zero_lbprim() -> LBPrim {
    return LBPrim { index: 0, bounds: zero_light_bounds() }
}

pub type LightBounds {
    pub bounds: Bounds3f
    pub direction: Vec3f
    pub flux: f32
    pub cos_theta_o: f32
    pub cos_theta_e: f32
    pub two_sided: i32
}

pub fn zero_light_bounds() -> LightBounds {
    return LightBounds { bounds: zero_bounds3f(), direction: zero_vec3f(), flux: 0.0, cos_theta_o: 0.0, cos_theta_e: 0.0, two_sided: 0 }
}

pub type LightLeSample {
    pub radiance: F32x4
    pub point: Vec3f
    pub direction: Vec3f
    pub normal: Vec3f
    pub position_pdf: f32
    pub direction_pdf: f32
    pub has_normal: i32
    pub valid: i32
    pub position_error: Vec3f
    pub uv: Vec2f
}

pub fn zero_light_le_sample() -> LightLeSample {
    return LightLeSample { radiance: zero_f32x4(), point: zero_vec3f(), direction: zero_vec3f(), normal: zero_vec3f(), position_pdf: 0.0, direction_pdf: 0.0, has_normal: 0, valid: 0, position_error: zero_vec3f(), uv: zero_vec2f() }
}

pub type LightLiSample {
    pub radiance: F32x4
    pub wi: Vec3f
    pub pdf: f32
    pub point: Vec3f
    pub is_delta: i32
    pub valid: i32
}

pub fn zero_light_li_sample() -> LightLiSample {
    return LightLiSample { radiance: zero_f32x4(), wi: zero_vec3f(), pdf: 0.0, point: zero_vec3f(), is_delta: 0, valid: 0 }
}

pub type LinearBVHNode {
    pub bounds: Bounds3f
    pub offset: i32
    pub count: i16
    pub axis: u8
    pub flags: u8
}

pub fn zero_linear_bvhnode() -> LinearBVHNode {
    return LinearBVHNode { bounds: zero_bounds3f(), offset: 0, count: 0, axis: 0, flags: 0 }
}

pub type LmlExrMeta56 {
    pub flags: i32
    pub full_resolution: i32
    pub data_window: I32Array4
    pub display_window: I32Array4
    pub chromaticities: I32Array8
    pub render_time: i32
    pub samples_per_pixel: i32
    pub mse: i32
}

pub fn zero_lml_exr_meta56() -> LmlExrMeta56 {
    return LmlExrMeta56 { flags: 0, full_resolution: 0, data_window: zero_i32_array4(), display_window: zero_i32_array4(), chromaticities: zero_i32_array8(), render_time: 0, samples_per_pixel: 0, mse: 0 }
}

pub type LmlExrMetadata {
    pub flags: i32
    pub full_resolution: i32
    pub data_window: I32Array4
    pub display_window: I32Array4
    pub chromaticities: F32Array8
    pub render_time: f32
    pub samples_per_pixel: i32
    pub mse: f32
}

pub fn zero_lml_exr_metadata() -> LmlExrMetadata {
    return LmlExrMetadata { flags: 0, full_resolution: 0, data_window: zero_i32_array4(), display_window: zero_i32_array4(), chromaticities: zero_f32_array8(), render_time: 0.0, samples_per_pixel: 0, mse: 0.0 }
}

pub type LmlImage {
    pub width: i32
    pub height: i32
    pub channels: i32
    pub format: i32
    pub encoding: i32
    pub color_space: i32
    pub pixels: usize
    pub bytes: i64
}

pub fn zero_lml_image() -> LmlImage {
    return LmlImage { width: 0, height: 0, channels: 0, format: 0, encoding: 0, color_space: 0, pixels: 0, bytes: 0 }
}

pub type LmlMIPMap {
    pub n_levels: i32
    pub wrap_mode: i32
    pub filter_mode: i32
    pub max_anisotropy: f32
    pub levels: usize
}

pub fn zero_lml_mipmap() -> LmlMIPMap {
    return LmlMIPMap { n_levels: 0, wrap_mode: 0, filter_mode: 0, max_anisotropy: 0.0, levels: 0 }
}

pub type LmlPlyTriQuadMesh {
    pub n_vertices: i32
    pub cap_vertices: i32
    pub positions: usize
    pub normals: usize
    pub uv: usize
    pub n_triangles: i32
    pub cap_triangles: i32
    pub triangles: usize
    pub n_quads: i32
    pub cap_quads: i32
    pub quads: usize
    pub n_faces: i32
    pub cap_faces: i32
    pub faces: usize
}

pub fn zero_lml_ply_tri_quad_mesh() -> LmlPlyTriQuadMesh {
    return LmlPlyTriQuadMesh { n_vertices: 0, cap_vertices: 0, positions: 0, normals: 0, uv: 0, n_triangles: 0, cap_triangles: 0, triangles: 0, n_quads: 0, cap_quads: 0, quads: 0, n_faces: 0, cap_faces: 0, faces: 0 }
}

pub type MBVH8Node {
    pub origin: F32Array3
    pub valid_mask_f: i32
    pub scale: F32Array3
    pub pad0: i32
    pub qx: Bytex8Array2
    pub qy: Bytex8Array2
    pub qz: Bytex8Array2
    pub child_idx: I32Array8
    pub child_meta: I16Array8
}

pub fn zero_mbvh8_node() -> MBVH8Node {
    return MBVH8Node { origin: zero_f32_array3(), valid_mask_f: 0, scale: zero_f32_array3(), pad0: 0, qx: zero_bytex8_array2(), qy: zero_bytex8_array2(), qz: zero_bytex8_array2(), child_idx: zero_i32_array8(), child_meta: zero_i16_array8() }
}

pub type MBVH8Pack {
    pub raw_mbvh: usize
    pub mbvh_nodes: usize
    pub n_mbvh: i32
    pub n_tri8: i32
    pub raw_tri8: usize
    pub tri8_verts: usize
    pub tri8_meta_base: usize
    pub tri8_prims: usize
    pub instances: usize
    pub n_instances: i32
    pub textures: usize
    pub raw_hot_curves: usize
    pub hot_curves: usize
    pub n_hot_curves: i32
    pub raw_alpha_verts: usize
    pub alpha_verts: usize
    pub alpha_meta_base: usize
    pub alpha_lanes: usize
    pub n_alpha_blks: i32
    pub raw_hot_blps: usize
    pub hot_blps: usize
    pub n_hot_blps: i32
    pub cap_flags: i32
}

pub fn zero_mbvh8_pack() -> MBVH8Pack {
    return MBVH8Pack { raw_mbvh: 0, mbvh_nodes: 0, n_mbvh: 0, n_tri8: 0, raw_tri8: 0, tri8_verts: 0, tri8_meta_base: 0, tri8_prims: 0, instances: 0, n_instances: 0, textures: 0, raw_hot_curves: 0, hot_curves: 0, n_hot_curves: 0, raw_alpha_verts: 0, alpha_verts: 0, alpha_meta_base: 0, alpha_lanes: 0, n_alpha_blks: 0, raw_hot_blps: 0, hot_blps: 0, n_hot_blps: 0, cap_flags: 0 }
}

pub type MLTBootstrap {
    pub weights: usize
    pub aliases: usize
    pub count: i32
}

pub fn zero_mltbootstrap() -> MLTBootstrap {
    return MLTBootstrap { weights: 0, aliases: 0, count: 0 }
}

pub type MajorantSeg {
    pub t_min: f32
    pub t_max: f32
    pub sigma_maj: F32x4
    pub valid: i32
}

pub fn zero_majorant_seg() -> MajorantSeg {
    return MajorantSeg { t_min: 0.0, t_max: 0.0, sigma_maj: zero_f32x4(), valid: 0 }
}

pub type MediumProps {
    pub sigma_a: F32x4
    pub sigma_s: F32x4
    pub le: F32x4
    pub phase_g: f32
}

pub fn zero_medium_props() -> MediumProps {
    return MediumProps { sigma_a: zero_f32x4(), sigma_s: zero_f32x4(), le: zero_f32x4(), phase_g: 0.0 }
}

pub type MortonPrim {
    pub primitive: i32
    pub morton: i32
    pub offset: i32
    pub bounds: Bounds3f
    pub centroid: Vec3f
}

pub fn zero_morton_prim() -> MortonPrim {
    return MortonPrim { primitive: 0, morton: 0, offset: 0, bounds: zero_bounds3f(), centroid: zero_vec3f() }
}

pub type PLSample {
    pub point: Vec2f
    pub density: f32
}

pub fn zero_plsample() -> PLSample {
    return PLSample { point: zero_vec2f(), density: 0.0 }
}

pub type ParamWeight {
    pub index: i32
    pub weight0: f32
    pub weight1: f32
}

pub fn zero_param_weight() -> ParamWeight {
    return ParamWeight { index: 0, weight0: 0.0, weight1: 0.0 }
}

pub type PbrtBVH {
    pub nodes: usize
    pub n_nodes: i32
    pub prims: usize
    pub n_prims: i32
    pub meshes: usize
    pub n_meshes: i32
    pub world_bounds: Bounds3f
    pub shapes: usize
    pub n_shapes: i32
    pub curves: usize
    pub n_curves: i32
    pub kdtree: usize
}

pub fn zero_pbrt_bvh() -> PbrtBVH {
    return PbrtBVH { nodes: 0, n_nodes: 0, prims: 0, n_prims: 0, meshes: 0, n_meshes: 0, world_bounds: zero_bounds3f(), shapes: 0, n_shapes: 0, curves: 0, n_curves: 0, kdtree: 0 }
}

pub type PbrtCamMinDiff {
    pub dx_position: Vec3f
    pub dy_position: Vec3f
    pub dx_direction: Vec3f
    pub dy_direction: Vec3f
}

pub fn zero_pbrt_cam_min_diff() -> PbrtCamMinDiff {
    return PbrtCamMinDiff { dx_position: zero_vec3f(), dy_position: zero_vec3f(), dx_direction: zero_vec3f(), dy_direction: zero_vec3f() }
}

pub type PbrtCamera {
    pub kind: i32
    pub has_screen_window: i32
    pub motion: usize
    pub render_from_camera: Transform
    pub fov: f32
    pub tan_half_fov: f32
    pub screen_x0: f32
    pub screen_x1: f32
    pub screen_y0: f32
    pub screen_y1: f32
    pub lens_radius: f32
    pub focal_distance: f32
    pub shutter_open: f32
    pub shutter_close: f32
    pub res_x: i32
    pub res_y: i32
    pub medium_id: i32
    pub render_origin: Vec3f
}

pub fn zero_pbrt_camera() -> PbrtCamera {
    return PbrtCamera { kind: 0, has_screen_window: 0, motion: 0, render_from_camera: zero_transform(), fov: 0.0, tan_half_fov: 0.0, screen_x0: 0.0, screen_x1: 0.0, screen_y0: 0.0, screen_y1: 0.0, lens_radius: 0.0, focal_distance: 0.0, shutter_open: 0.0, shutter_close: 0.0, res_x: 0, res_y: 0, medium_id: 0, render_origin: zero_vec3f() }
}

pub type PbrtFilm {
    pub width: i32
    pub height: i32
    pub x0: i32
    pub y0: i32
    pub x1: i32
    pub y1: i32
    pub imaging_ratio: f32
    pub max_component: f32
    pub flags: i32
    pub pixels: usize
    pub splats: usize
    pub pixel_filter: PbrtFilter
    pub options: FilmOptions
    pub aux: usize
}

pub fn zero_pbrt_film() -> PbrtFilm {
    return PbrtFilm { width: 0, height: 0, x0: 0, y0: 0, x1: 0, y1: 0, imaging_ratio: 0.0, max_component: 0.0, flags: 0, pixels: 0, splats: 0, pixel_filter: zero_pbrt_filter(), options: zero_film_options(), aux: 0 }
}

pub type PbrtFilter {
    pub kind: i32
    pub radius_x: f32
    pub radius_y: f32
    pub param_a: f32
    pub param_b: f32
}

pub fn zero_pbrt_filter() -> PbrtFilter {
    return PbrtFilter { kind: 0, radius_x: 0.0, radius_y: 0.0, param_a: 0.0, param_b: 0.0 }
}

pub type PbrtImage {
    pub width: i32
    pub height: i32
    pub channels: i32
    pub format: i32
    pub encoding: i32
    pub color_space: i32
    pub pixels: usize
    pub bytes: i64
}

pub fn zero_pbrt_image() -> PbrtImage {
    return PbrtImage { width: 0, height: 0, channels: 0, format: 0, encoding: 0, color_space: 0, pixels: 0, bytes: 0 }
}

pub type PbrtInstance {
    pub prototype_bvh: usize
    pub world_from_object: Transform
    pub swaps_handedness: i32
    pub motion: usize
}

pub fn zero_pbrt_instance() -> PbrtInstance {
    return PbrtInstance { prototype_bvh: 0, world_from_object: zero_transform(), swaps_handedness: 0, motion: 0 }
}

pub type PbrtLight {
    pub kind: i32
    pub render_from_light: Transform
    pub rgb: Vec3f
    pub scale: f32
    pub position_or_direction: Vec3f
    pub direction: Vec3f
    pub p0: f32
    pub p1: f32
    pub mesh_id: i32
    pub flags: i32
    pub medium_id: i32
    pub aux: usize
    pub full_distribution: usize
    pub compensated_distribution: usize
    pub scene_center: Vec3f
    pub photometric_proxy: f32
    pub polynomial: F32Array4
    pub spectrum_kind: i32
    pub spectrum_table: usize
}

pub fn zero_pbrt_light() -> PbrtLight {
    return PbrtLight { kind: 0, render_from_light: zero_transform(), rgb: zero_vec3f(), scale: 0.0, position_or_direction: zero_vec3f(), direction: zero_vec3f(), p0: 0.0, p1: 0.0, mesh_id: 0, flags: 0, medium_id: 0, aux: 0, full_distribution: 0, compensated_distribution: 0, scene_center: zero_vec3f(), photometric_proxy: 0.0, polynomial: zero_f32_array4(), spectrum_kind: 0, spectrum_table: 0 }
}

pub type PbrtLightArray2 {
    pub item0: PbrtLight
    pub item1: PbrtLight
}

pub fn zero_pbrt_light_array2() -> PbrtLightArray2 {
    return PbrtLightArray2 { item0: zero_pbrt_light(), item1: zero_pbrt_light() }
}

pub type PbrtLightArray4 {
    pub item0: PbrtLight
    pub item1: PbrtLight
    pub item2: PbrtLight
    pub item3: PbrtLight
}

pub fn zero_pbrt_light_array4() -> PbrtLightArray4 {
    return PbrtLightArray4 { item0: zero_pbrt_light(), item1: zero_pbrt_light(), item2: zero_pbrt_light(), item3: zero_pbrt_light() }
}

pub type PbrtLightArray6 {
    pub item0: PbrtLight
    pub item1: PbrtLight
    pub item2: PbrtLight
    pub item3: PbrtLight
    pub item4: PbrtLight
    pub item5: PbrtLight
}

pub fn zero_pbrt_light_array6() -> PbrtLightArray6 {
    return PbrtLightArray6 { item0: zero_pbrt_light(), item1: zero_pbrt_light(), item2: zero_pbrt_light(), item3: zero_pbrt_light(), item4: zero_pbrt_light(), item5: zero_pbrt_light() }
}

pub type PbrtLightSampler {
    pub kind: i32
    pub n_lights: i32
    pub lights: usize
    pub power: PowerAlias
    pub bvh_data: usize
    pub n_pairs: i32
    pub infinite_indices: usize
    pub n_infinite: i32
    pub bit_trails: usize
    pub trail_depths: usize
    pub infinite_flags: usize
}

pub fn zero_pbrt_light_sampler() -> PbrtLightSampler {
    return PbrtLightSampler { kind: 0, n_lights: 0, lights: 0, power: zero_power_alias(), bvh_data: 0, n_pairs: 0, infinite_indices: 0, n_infinite: 0, bit_trails: 0, trail_depths: 0, infinite_flags: 0 }
}

pub type PbrtMaterial {
    pub kind: i32
    pub texture0: i32
    pub texture1: i32
    pub texture2: i32
    pub rgb0: Vec3f
    pub rgb1: Vec3f
    pub rgb2: Vec3f
    pub roughness_u: f32
    pub roughness_v: f32
    pub eta: f32
    pub param0: f32
    pub param1: f32
    pub remap_roughness: i32
    pub baked0: F32Array4
    pub baked1: F32Array4
    pub baked2: F32Array4
    pub baked3: F32Array4
    pub baked_flags: i32
    pub rgb_spaces: AddrArray3
    pub seed: i32
    pub sample_count: i32
    pub max_depth: i32
    pub texture3: i32
    pub texture4: i32
    pub layer_params: I32I32F32ResultArray2
    pub layer_flags: i32
    pub spectra: usize
}

pub fn zero_pbrt_material() -> PbrtMaterial {
    return PbrtMaterial { kind: 0, texture0: 0, texture1: 0, texture2: 0, rgb0: zero_vec3f(), rgb1: zero_vec3f(), rgb2: zero_vec3f(), roughness_u: 0.0, roughness_v: 0.0, eta: 0.0, param0: 0.0, param1: 0.0, remap_roughness: 0, baked0: zero_f32_array4(), baked1: zero_f32_array4(), baked2: zero_f32_array4(), baked3: zero_f32_array4(), baked_flags: 0, rgb_spaces: zero_addr_array3(), seed: 0, sample_count: 0, max_depth: 0, texture3: 0, texture4: 0, layer_params: zero_i32_i32_f32_result_array2(), layer_flags: 0, spectra: 0 }
}

pub type PbrtPreparedBSDF {
    pub kind: i32
    pub flags: i32
    pub f0: f32
    pub f1: f32
    pub frame: Frame
    pub wo_local: Vec3f
    pub distribution0: TrowbridgeReitz
    pub distribution1: TrowbridgeReitz
    pub spec0: F32x4
    pub spec1: F32x4
    pub spec2: F32x4
    pub material: usize
    pub coating_g: f32
    pub wo_pdf: Vec3f
}

pub fn zero_pbrt_prepared_bsdf() -> PbrtPreparedBSDF {
    return PbrtPreparedBSDF { kind: 0, flags: 0, f0: 0.0, f1: 0.0, frame: zero_frame(), wo_local: zero_vec3f(), distribution0: zero_trowbridge_reitz(), distribution1: zero_trowbridge_reitz(), spec0: zero_f32x4(), spec1: zero_f32x4(), spec2: zero_f32x4(), material: 0, coating_g: 0.0, wo_pdf: zero_vec3f() }
}

pub type PbrtProcTexData {
    pub tex_a: i32
    pub tex_b: i32
    pub tex_c: i32
    pub octaves_or_dim: i32
    pub c0: Vec3f
    pub c1: Vec3f
    pub v10: Vec3f
    pub v11: Vec3f
    pub p0: f32
    pub p1: f32
    pub p2: f32
    pub p3: f32
    pub texture_from_render: SquareMatrix4
    pub mapping_u: Vec3f
    pub mapping_v: Vec3f
    pub mapping_kind: i32
}

pub fn zero_pbrt_proc_tex_data() -> PbrtProcTexData {
    return PbrtProcTexData { tex_a: 0, tex_b: 0, tex_c: 0, octaves_or_dim: 0, c0: zero_vec3f(), c1: zero_vec3f(), v10: zero_vec3f(), v11: zero_vec3f(), p0: 0.0, p1: 0.0, p2: 0.0, p3: 0.0, texture_from_render: zero_square_matrix4(), mapping_u: zero_vec3f(), mapping_v: zero_vec3f(), mapping_kind: 0 }
}

pub type PbrtRayDiff {
    pub rx_origin: Vec3f
    pub ry_origin: Vec3f
    pub rx_direction: Vec3f
    pub ry_direction: Vec3f
}

pub fn zero_pbrt_ray_diff() -> PbrtRayDiff {
    return PbrtRayDiff { rx_origin: zero_vec3f(), ry_origin: zero_vec3f(), rx_direction: zero_vec3f(), ry_direction: zero_vec3f() }
}

pub type PbrtScene {
    pub camera: PbrtCamera
    pub film: PbrtFilm
    pub sampler_kind: i32
    pub spp: i32
    pub integrator_kind: i32
    pub max_depth: i32
    pub light_sampler_kind: i32
    pub output_filename: usize
    pub base_dir: usize
    pub meshes: usize
    pub n_meshes: i32
    pub cap_meshes: i32
    pub textures: usize
    pub n_textures: i32
    pub cap_textures: i32
    pub materials: usize
    pub n_materials: i32
    pub cap_materials: i32
    pub lights: usize
    pub n_lights: i32
    pub cap_lights: i32
    pub bvh: PbrtBVH
    pub light_sampler: PbrtLightSampler
    pub media: usize
    pub n_media: i32
    pub cap_media: i32
    pub curves: usize
    pub n_curves: i32
    pub n_curve_parents: i32
    pub shapes: usize
    pub n_shapes: i32
    pub cap_shapes: i32
    pub seed: i32
    pub use_wavefront: i32
    pub extra_int: i32
    pub extra_float: f32
    pub images: usize
    pub n_images: i32
    pub cap_images: i32
    pub infinite_light_ids: usize
    pub n_infinite_lights: i32
    pub accel_kind: i32
    pub accel_aux: usize
    pub chains_or_permutation_seed: i32
    pub large_step_probability: f32
    pub randomization: i32
    pub grid_width: i32
    pub disable_stratified_jitter: i32
    pub disabled_jitter_mask: i32
    pub regularize: i32
}

pub fn zero_pbrt_scene() -> PbrtScene {
    return PbrtScene { camera: zero_pbrt_camera(), film: zero_pbrt_film(), sampler_kind: 0, spp: 0, integrator_kind: 0, max_depth: 0, light_sampler_kind: 0, output_filename: 0, base_dir: 0, meshes: 0, n_meshes: 0, cap_meshes: 0, textures: 0, n_textures: 0, cap_textures: 0, materials: 0, n_materials: 0, cap_materials: 0, lights: 0, n_lights: 0, cap_lights: 0, bvh: zero_pbrt_bvh(), light_sampler: zero_pbrt_light_sampler(), media: 0, n_media: 0, cap_media: 0, curves: 0, n_curves: 0, n_curve_parents: 0, shapes: 0, n_shapes: 0, cap_shapes: 0, seed: 0, use_wavefront: 0, extra_int: 0, extra_float: 0.0, images: 0, n_images: 0, cap_images: 0, infinite_light_ids: 0, n_infinite_lights: 0, accel_kind: 0, accel_aux: 0, chains_or_permutation_seed: 0, large_step_probability: 0.0, randomization: 0, grid_width: 0, disable_stratified_jitter: 0, disabled_jitter_mask: 0, regularize: 0 }
}

pub type PbrtShape {
    pub kind: i32
    pub render_from_object: Transform
    pub p0: f32
    pub p1: f32
    pub p2: f32
    pub p3: f32
    pub p4: f32
    pub p5: f32
    pub extra: usize
    pub mat_id: i32
    pub area_light_id: i32
    pub reverse_orient: i32
    pub swaps_handedness: i32
    pub inside_med_id: i32
    pub outside_med_id: i32
}

pub fn zero_pbrt_shape() -> PbrtShape {
    return PbrtShape { kind: 0, render_from_object: zero_transform(), p0: 0.0, p1: 0.0, p2: 0.0, p3: 0.0, p4: 0.0, p5: 0.0, extra: 0, mat_id: 0, area_light_id: 0, reverse_orient: 0, swaps_handedness: 0, inside_med_id: 0, outside_med_id: 0 }
}

pub type PbrtTexture {
    pub kind: i32
    pub flags: i32
    pub value: Vec3f
    pub u_scale: f32
    pub v_scale: f32
    pub u_offset: f32
    pub v_offset: f32
    pub mip_map: usize
    pub extra: usize
    pub rgb_space: usize
}

pub fn zero_pbrt_texture() -> PbrtTexture {
    return PbrtTexture { kind: 0, flags: 0, value: zero_vec3f(), u_scale: 0.0, v_scale: 0.0, u_offset: 0.0, v_offset: 0.0, mip_map: 0, extra: 0, rgb_space: 0 }
}

pub type PbrtTriMesh {
    pub n_verts: i32
    pub n_tris: i32
    pub positions: usize
    pub normals: usize
    pub uv: usize
    pub indices: usize
    pub mat_id: i32
    pub area_light_base: i32
    pub reverse_orient: i32
    pub inside_med_id: i32
    pub outside_med_id: i32
    pub order: i32
}

pub fn zero_pbrt_tri_mesh() -> PbrtTriMesh {
    return PbrtTriMesh { n_verts: 0, n_tris: 0, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: 0, outside_med_id: 0, order: 0 }
}

pub type Portal {
    pub resolution: i32
    pub frame: Frame
    pub rgb: usize
    pub summed_area_table: usize
}

pub fn zero_portal() -> Portal {
    return Portal { resolution: 0, frame: zero_frame(), rgb: 0, summed_area_table: 0 }
}

pub type PortalDir {
    pub wi: Vec3f
    pub jacobian: f32
}

pub fn zero_portal_dir() -> PortalDir {
    return PortalDir { wi: zero_vec3f(), jacobian: 0.0 }
}

pub type PortalMap {
    pub uv: Vec2f
    pub jacobian: f32
}

pub fn zero_portal_map() -> PortalMap {
    return PortalMap { uv: zero_vec2f(), jacobian: 0.0 }
}

pub type PortalSample {
    pub direction: Vec3f
    pub pdf: f32
    pub radiance: Vec3f
}

pub fn zero_portal_sample() -> PortalSample {
    return PortalSample { direction: zero_vec3f(), pdf: 0.0, radiance: zero_vec3f() }
}

pub type PowerAlias {
    pub pmf: usize
    pub thresholds: usize
    pub indices: usize
    pub sum: f64
}

pub fn zero_power_alias() -> PowerAlias {
    return PowerAlias { pmf: 0, thresholds: 0, indices: 0, sum: 0.0 }
}

pub type QuadricRoots {
    pub origin: Vec3f
    pub direction: Vec3f
    pub t0: f32
    pub t1: f32
    pub retry: bool
    pub valid: bool
}

pub fn zero_quadric_roots() -> QuadricRoots {
    return QuadricRoots { origin: zero_vec3f(), direction: zero_vec3f(), t0: 0.0, t1: 0.0, retry: false, valid: false }
}

pub type RGBColorSpace {
    pub red: Vec2f
    pub green: Vec2f
    pub blue: Vec2f
    pub white: Vec2f
    pub xyz_from_rgb: SquareMatrix3
    pub rgb_from_xyz: SquareMatrix3
    pub illuminant: usize
    pub spectrum_table: usize
}

pub fn zero_rgbcolor_space() -> RGBColorSpace {
    return RGBColorSpace { red: zero_vec2f(), green: zero_vec2f(), blue: zero_vec2f(), white: zero_vec2f(), xyz_from_rgb: zero_square_matrix3(), rgb_from_xyz: zero_square_matrix3(), illuminant: 0, spectrum_table: 0 }
}

pub type RGBSigmoidPoly {
    pub a: f32
    pub b: f32
    pub c: f32
}

pub fn zero_rgbsigmoid_poly() -> RGBSigmoidPoly {
    return RGBSigmoidPoly { a: 0.0, b: 0.0, c: 0.0 }
}

pub type Ray {
    pub origin: Vec3f
    pub direction: Vec3f
    pub time: f32
    pub medium: i32
}

pub fn zero_ray() -> Ray {
    return Ray { origin: zero_vec3f(), direction: zero_vec3f(), time: 0.0, medium: 0 }
}

pub type RealisticCameraWiSample {
    pub we: f32
    pub wi: Vec3f
    pub pdf: f32
    pub p_lens: Vec3f
    pub p_raster: Vec2f
    pub valid: i32
}

pub fn zero_realistic_camera_wi_sample() -> RealisticCameraWiSample {
    return RealisticCameraWiSample { we: 0.0, wi: zero_vec3f(), pdf: 0.0, p_lens: zero_vec3f(), p_raster: zero_vec2f(), valid: 0 }
}

pub type RectAngles {
    pub gamma0: f32
    pub gamma1: f32
    pub gamma2: f32
    pub gamma3: f32
    pub b0: f32
    pub b1: f32
}

pub fn zero_rect_angles() -> RectAngles {
    return RectAngles { gamma0: 0.0, gamma1: 0.0, gamma2: 0.0, gamma3: 0.0, b0: 0.0, b1: 0.0 }
}

pub type SPPMDeposit {
    pub pixel: i32
    pub value: Vec3f
}

pub fn zero_sppmdeposit() -> SPPMDeposit {
    return SPPMDeposit { pixel: 0, value: zero_vec3f() }
}

pub type SampledWavelengths {
    pub lambda: F32x4
    pub density: F32x4
}

pub fn zero_sampled_wavelengths() -> SampledWavelengths {
    return SampledWavelengths { lambda: zero_f32x4(), density: zero_f32x4() }
}

pub type SlabRes {
    pub mask: u8
    pub t_near: F32x8
}

pub fn zero_slab_res() -> SlabRes {
    return SlabRes { mask: 0, t_near: zero_f32x8() }
}

pub type SquareMatrix3 {
    pub elements: F32Array9
}

pub fn zero_square_matrix3() -> SquareMatrix3 {
    return SquareMatrix3 { elements: zero_f32_array9() }
}

pub type SquareMatrix4 {
    pub rows: F32x4Array4
}

pub fn zero_square_matrix4() -> SquareMatrix4 {
    return SquareMatrix4 { rows: zero_f32x4_array4() }
}

pub type SurfaceInteraction {
    pub p: Vec3f
    pub error: Vec3f
    pub wo: Vec3f
    pub normal: Vec3f
    pub shading_normal: Vec3f
    pub dpdu: Vec3f
    pub dpdv: Vec3f
    pub uv: Vec2f
    pub t: f32
    pub material: i32
    pub light: i32
    pub mesh: i32
    pub face: i32
    pub inside: i32
    pub outside: i32
    pub dndu: Vec3f
    pub dndv: Vec3f
    pub shading_dpdu: Vec3f
    pub shading_dpdv: Vec3f
}

pub fn zero_surface_interaction() -> SurfaceInteraction {
    return SurfaceInteraction { p: zero_vec3f(), error: zero_vec3f(), wo: zero_vec3f(), normal: zero_vec3f(), shading_normal: zero_vec3f(), dpdu: zero_vec3f(), dpdv: zero_vec3f(), uv: zero_vec2f(), t: 0.0, material: 0, light: 0, mesh: 0, face: 0, inside: 0, outside: 0, dndu: zero_vec3f(), dndv: zero_vec3f(), shading_dpdu: zero_vec3f(), shading_dpdv: zero_vec3f() }
}

pub type TextureDiffs {
    pub uv: F32x4
    pub dpdx: Vec3f
    pub dpdy: Vec3f
    pub geometric_normal: Vec3f
}

pub fn zero_texture_diffs() -> TextureDiffs {
    return TextureDiffs { uv: zero_f32x4(), dpdx: zero_vec3f(), dpdy: zero_vec3f(), geometric_normal: zero_vec3f() }
}

pub type TextureDiffsFlagResult {
    pub value: TextureDiffs
    pub flag: bool
}

pub fn zero_texture_diffs_flag_result() -> TextureDiffsFlagResult {
    return TextureDiffsFlagResult { value: zero_texture_diffs(), flag: false }
}

pub type Transform {
    pub matrix: SquareMatrix4
    pub inverse: SquareMatrix4
}

pub fn zero_transform() -> Transform {
    return Transform { matrix: zero_square_matrix4(), inverse: zero_square_matrix4() }
}

pub type TriQuadMesh {
    pub n_vertices: i32
    pub cap_vertices: i32
    pub positions: usize
    pub normals: usize
    pub uv: usize
    pub n_triangles: i32
    pub cap_triangles: i32
    pub triangles: usize
    pub n_quads: i32
    pub cap_quads: i32
    pub quads: usize
    pub n_faces: i32
    pub cap_faces: i32
    pub faces: usize
}

pub fn zero_tri_quad_mesh() -> TriQuadMesh {
    return TriQuadMesh { n_vertices: 0, cap_vertices: 0, positions: 0, normals: 0, uv: 0, n_triangles: 0, cap_triangles: 0, triangles: 0, n_quads: 0, cap_quads: 0, quads: 0, n_faces: 0, cap_faces: 0, faces: 0 }
}

pub type TrowbridgeReitz {
    pub alpha_x: f32
    pub alpha_y: f32
}

pub fn zero_trowbridge_reitz() -> TrowbridgeReitz {
    return TrowbridgeReitz { alpha_x: 0.0, alpha_y: 0.0 }
}

pub type V4Pair {
    pub lo: F32x4
    pub hi: F32x4
}

pub fn zero_v4_pair() -> V4Pair {
    return V4Pair { lo: zero_f32x4(), hi: zero_f32x4() }
}

pub type Vec2f {
    pub x: f32
    pub y: f32
}

pub fn zero_vec2f() -> Vec2f {
    return Vec2f { x: 0.0, y: 0.0 }
}

pub type Vec2fArray3 {
    pub item0: Vec2f
    pub item1: Vec2f
    pub item2: Vec2f
}

pub fn zero_vec2f_array3() -> Vec2fArray3 {
    return Vec2fArray3 { item0: zero_vec2f(), item1: zero_vec2f(), item2: zero_vec2f() }
}

pub type Vec2fF32Result {
    pub a: Vec2f
    pub b: f32
}

pub fn zero_vec2f_f32_result() -> Vec2fF32Result {
    return Vec2fF32Result { a: zero_vec2f(), b: 0.0 }
}

pub type Vec3f {
    pub x: f32
    pub y: f32
    pub z: f32
}

pub fn zero_vec3f() -> Vec3f {
    return Vec3f { x: 0.0, y: 0.0, z: 0.0 }
}

pub type Vec3fArray3 {
    pub item0: Vec3f
    pub item1: Vec3f
    pub item2: Vec3f
}

pub fn zero_vec3f_array3() -> Vec3fArray3 {
    return Vec3fArray3 { item0: zero_vec3f(), item1: zero_vec3f(), item2: zero_vec3f() }
}

pub type Vec3fArray4 {
    pub item0: Vec3f
    pub item1: Vec3f
    pub item2: Vec3f
    pub item3: Vec3f
}

pub fn zero_vec3f_array4() -> Vec3fArray4 {
    return Vec3fArray4 { item0: zero_vec3f(), item1: zero_vec3f(), item2: zero_vec3f(), item3: zero_vec3f() }
}

pub type Vec3fF32Result {
    pub a: Vec3f
    pub b: f32
}

pub fn zero_vec3f_f32_result() -> Vec3fF32Result {
    return Vec3fF32Result { a: zero_vec3f(), b: 0.0 }
}

pub type Vec3fVec2fF32Result {
    pub a: Vec3f
    pub b: Vec2f
    pub c: f32
}

pub fn zero_vec3f_vec2f_f32_result() -> Vec3fVec2fF32Result {
    return Vec3fVec2fF32Result { a: zero_vec3f(), b: zero_vec2f(), c: 0.0 }
}

pub type Vec3fVec3fResult {
    pub a: Vec3f
    pub b: Vec3f
}

pub fn zero_vec3f_vec3f_result() -> Vec3fVec3fResult {
    return Vec3fVec3fResult { a: zero_vec3f(), b: zero_vec3f() }
}

pub type Visible {
    pub valid: i32
    pub geometry: F32Array13
    pub rho: F32x4
}

pub fn zero_visible() -> Visible {
    return Visible { valid: 0, geometry: zero_f32_array13(), rho: zero_f32x4() }
}

pub type TreeProbe {
    pub x: f32
    pub y: f32
    pub scale: f32
    pub sample: f32
    pub expected_pmf: f32
}

pub fn zero_tree_probe() -> TreeProbe {
    return TreeProbe { x: 0.0, y: 0.0, scale: 0.0, sample: 0.0, expected_pmf: 0.0 }
}
