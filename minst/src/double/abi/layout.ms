// Byte offsets in the native scene and acceleration records.
pub const ALPHA_LANE_MESH_ID: usize = 0
pub const ALPHA_LANE_TRI_IDX: usize = 4
pub const ALPHA_LANE_ALPHA_TID: usize = 8
pub const ALPHA_LANE_U0: usize = 16
pub const ALPHA_LANE_V0: usize = 24
pub const ALPHA_LANE_U1: usize = 32
pub const ALPHA_LANE_V1: usize = 40
pub const ALPHA_LANE_U2: usize = 48
pub const ALPHA_LANE_V2: usize = 56
pub const ALPHA_LANE_SIZE: usize = 64

pub const BDPT_CAMERA_WI_SAMPLE_WEIGHT: usize = 0
pub const BDPT_CAMERA_WI_SAMPLE_WI: usize = 8
pub const BDPT_CAMERA_WI_SAMPLE_PDF: usize = 32
pub const BDPT_CAMERA_WI_SAMPLE_RASTER: usize = 40
pub const BDPT_CAMERA_WI_SAMPLE_LENS: usize = 56
pub const BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL: usize = 80
pub const BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF: usize = 104
pub const BDPT_CAMERA_WI_SAMPLE_SIZE: usize = 112

pub const BDPT_RENDER_CTX_SCENE: usize = 0
pub const BDPT_RENDER_CTX_POWER_SAMPLER: usize = 8
pub const BDPT_RENDER_CTX_HAS_INTERFACE: usize = 16
pub const BDPT_RENDER_CTX_SPLAT_SCALE: usize = 24
pub const BDPT_RENDER_CTX_STRATEGIES: usize = 32
pub const BDPT_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 40
pub const BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 48
pub const BDPT_RENDER_CTX_SIZE: usize = 144

pub const BDPT_VERTEX_KIND: usize = 0
pub const BDPT_VERTEX_DELTA: usize = 4
pub const BDPT_VERTEX_TIME: usize = 8
pub const BDPT_VERTEX_ORTHO_AREA: usize = 16
pub const BDPT_VERTEX_BETA: usize = 32
pub const BDPT_VERTEX_PDF_FORWARD: usize = 64
pub const BDPT_VERTEX_PDF_REVERSE: usize = 72
pub const BDPT_VERTEX_POSITION: usize = 80
pub const BDPT_VERTEX_POSITION_ERROR: usize = 104
pub const BDPT_VERTEX_WO: usize = 128
pub const BDPT_VERTEX_GEOMETRIC_NORMAL: usize = 152
pub const BDPT_VERTEX_SHADING_NORMAL: usize = 176
pub const BDPT_VERTEX_DPDU: usize = 200
pub const BDPT_VERTEX_UV: usize = 224
pub const BDPT_VERTEX_MATERIAL_ID: usize = 240
pub const BDPT_VERTEX_LIGHT_ID: usize = 244
pub const BDPT_VERTEX_ON_SURFACE: usize = 248
pub const BDPT_VERTEX_IS_INFINITE: usize = 252
pub const BDPT_VERTEX_REGULARIZE: usize = 256
pub const BDPT_VERTEX_TRIANGLE: usize = 260
pub const BDPT_VERTEX_TEXTURE_DIFFERENTIALS: usize = 288
pub const BDPT_VERTEX_MEDIUM_INSIDE: usize = 384
pub const BDPT_VERTEX_MEDIUM_OUTSIDE: usize = 388
pub const BDPT_VERTEX_PHASE_G: usize = 392
pub const BDPT_VERTEX_SIZE: usize = 416
// Camera and light vertices share one stack buffer.
pub const BDPT_LOCAL_PATH_BYTES: usize = 2 * 64 * 416

pub const BFS_LEVEL_CTX_CHUNK_START: usize = 0
pub const BFS_LEVEL_CTX_CUR_TRIS: usize = 8
pub const BFS_LEVEL_CTX_PTS: usize = 16
pub const BFS_LEVEL_CTX_SPLITS: usize = 24
pub const BFS_LEVEL_CTX_CHUNK_DONE: usize = 32
pub const BFS_LEVEL_CTX_CHUNK_SPLIT: usize = 40
pub const BFS_LEVEL_CTX_RENDER_FROM_OBJECT: usize = 48
pub const BFS_LEVEL_CTX_FORCE_STOP: usize = 56
pub const BFS_LEVEL_CTX_MAX_DIST: usize = 64
pub const BFS_LEVEL_CTX_OUT_TRIS: usize = 72
pub const BFS_LEVEL_CTX_DONE_OFF: usize = 80
pub const BFS_LEVEL_CTX_HT: usize = 88
pub const BFS_LEVEL_CTX_HT_MASK: usize = 96
pub const BFS_LEVEL_CTX_SPLIT_SLOTS: usize = 104
pub const BFS_LEVEL_CTX_CHUNK_NEW_EDGES: usize = 112
pub const BFS_LEVEL_CTX_OOM_FLAG: usize = 120
pub const BFS_LEVEL_CTX_P_DATA: usize = 128
pub const BFS_LEVEL_CTX_N_DATA: usize = 136
pub const BFS_LEVEL_CTX_UV_DATA: usize = 144
pub const BFS_LEVEL_CTX_BASE_VERT: usize = 152
pub const BFS_LEVEL_CTX_NEW_VERT_OFF: usize = 160
pub const BFS_LEVEL_CTX_NEXT_TRIS: usize = 168
pub const BFS_LEVEL_CTX_SPLIT_OFF: usize = 176
pub const BFS_LEVEL_CTX_SPLIT_FLAGS: usize = 184
pub const BFS_LEVEL_CTX_SIZE: usize = 192

pub const DISP_ORDER_SPLIT: usize = 0
pub const DISP_ORDER_NEXT_NODE: usize = 8
pub const DISP_ORDER_NEXT_FACE: usize = 16
pub const DISP_ORDER_SIZE: usize = 24
pub const DISP_ORDER_TABLE_SIZE: usize = 792

pub const BFS_NEW_EDGE_FIRST: usize = 0
pub const BFS_NEW_EDGE_SECOND: usize = 4
pub const BFS_NEW_EDGE_SLOT: usize = 8
pub const BFS_NEW_EDGE_SIZE: usize = 12

pub const BFS_NEW_EDGE_VEC_ENTRIES: usize = 0
pub const BFS_NEW_EDGE_VEC_LENGTH: usize = 8
pub const BFS_NEW_EDGE_VEC_CAPACITY: usize = 16
pub const BFS_NEW_EDGE_VEC_SIZE: usize = 24

pub const BFS_REHASH_CTX_OLD_HASH: usize = 0
pub const BFS_REHASH_CTX_NEW_HASH: usize = 8
pub const BFS_REHASH_CTX_NEW_MASK: usize = 16
pub const BFS_REHASH_CTX_SIZE: usize = 24

pub const BFS_SPLIT_TRI_FIRST: usize = 0
pub const BFS_SPLIT_TRI_SECOND: usize = 4
pub const BFS_SPLIT_TRI_CORNER: usize = 8
pub const BFS_SPLIT_TRI_SIZE: usize = 12

pub const BILINEAR_PATCH_DATA_P00: usize = 0
pub const BILINEAR_PATCH_DATA_P01: usize = 24
pub const BILINEAR_PATCH_DATA_P10: usize = 48
pub const BILINEAR_PATCH_DATA_P11: usize = 72
pub const BILINEAR_PATCH_DATA_N00: usize = 96
pub const BILINEAR_PATCH_DATA_N01: usize = 120
pub const BILINEAR_PATCH_DATA_N10: usize = 144
pub const BILINEAR_PATCH_DATA_N11: usize = 168
pub const BILINEAR_PATCH_DATA_UV00: usize = 192
pub const BILINEAR_PATCH_DATA_UV01: usize = 208
pub const BILINEAR_PATCH_DATA_UV10: usize = 224
pub const BILINEAR_PATCH_DATA_UV11: usize = 240
pub const BILINEAR_PATCH_DATA_HAS_NORMALS: usize = 256
pub const BILINEAR_PATCH_DATA_HAS_UV: usize = 260
pub const BILINEAR_PATCH_DATA_SIZE: usize = 264

pub const BOUNDS2F_SIZE: usize = 32

pub const BOUNDS3F_SIZE: usize = 48

pub const BSSRDF_TABLE_G: usize = 0
pub const BSSRDF_TABLE_ETA: usize = 8
pub const BSSRDF_TABLE_N_RHO: usize = 16
pub const BSSRDF_TABLE_N_RADIUS: usize = 20
pub const BSSRDF_TABLE_RHO_SAMPLES: usize = 24
pub const BSSRDF_TABLE_RADIUS_SAMPLES: usize = 824
pub const BSSRDF_TABLE_PROFILE: usize = 1336
pub const BSSRDF_TABLE_RHO_EFF: usize = 52536
pub const BSSRDF_TABLE_PROFILE_CDF: usize = 53336
pub const BSSRDF_TABLE_SIZE: usize = 104536

pub const BSSRDF_TABLE_NODE_TBL: usize = 8

pub const BUCKET_WEIGHT: usize = 8
pub const BUCKET_SPLAT: usize = 16
pub const BUCKET_SIZE: usize = 24

pub const BVH_BUILD_PRIM_PMIN_MID: usize = 0
pub const BVH_BUILD_PRIM_PMAX_TID: usize = 32
pub const BVH_BUILD_PRIM_SIZE: usize = 64

pub const BVH_BUILD_TASK_CTX_BPRIMS: usize = 0
pub const BVH_BUILD_TASK_CTX_TMP_NODES: usize = 8
pub const BVH_BUILD_TASK_CTX_ORDERED: usize = 16
pub const BVH_BUILD_TASK_CTX_TOP_NODES: usize = 24
pub const BVH_BUILD_TASK_CTX_TASK_TOP_IDS: usize = 32
pub const BVH_BUILD_TASK_CTX_TASK_SRC: usize = 40
pub const BVH_BUILD_TASK_CTX_TASK_CNT: usize = 48
pub const BVH_BUILD_TASK_CTX_LEAF_STOP: usize = 56
pub const BVH_BUILD_TASK_CTX_TASK_ORDER: usize = 64
pub const BVH_BUILD_TASK_CTX_SIZE: usize = 72

pub const BVH_PRIM_REF_MESH_ID: usize = 0
pub const BVH_PRIM_REF_TRIANGLE_ID: usize = 4
pub const BVH_PRIM_REF_SIZE: usize = 8

pub const BVH_RELOC_CTX_NODES: usize = 0
pub const BVH_RELOC_CTX_DESTINATION: usize = 8
pub const BVH_RELOC_CTX_TASK_SOURCE: usize = 16
pub const BVH_RELOC_CTX_TASK_DESTINATION: usize = 24
pub const BVH_RELOC_CTX_TASK_COUNT: usize = 32
pub const BVH_RELOC_CTX_SIZE: usize = 40

pub const CURVE_HEAD_SIZE: usize = 128

pub const CURVE_PAGES_COUNT: usize = 8
pub const CURVE_PAGES_CAPACITY: usize = 12
pub const CURVE_PAGES_SIZE: usize = 16

pub const CURVE_PARENT_METADATA: usize = 128
pub const CURVE_PARENT_FIRST: usize = 152
pub const CURVE_PARENT_DEPTH: usize = 156
pub const CURVE_PARENT_RIBBON_ID: usize = 160
pub const CURVE_PARENT_OWNED: usize = 168
pub const CURVE_PARENT_SIZE: usize = 176

pub const CURVE_RAY_PREP_LENGTH: usize = 0
pub const CURVE_RAY_PREP_ORIGIN: usize = 40
pub const CURVE_RAY_PREP_RAY_DIRECTION: usize = 64
pub const CURVE_RAY_PREP_SIZE: usize = 88

pub const CURVE_RIBBON_SIZE: usize = 64

pub const CURVE_STORE_COUNT: usize = 48
pub const CURVE_STORE_TRANSFORMS: usize = 56
pub const CURVE_STORE_SIZE: usize = 64

pub const CURVE_XF_PREVIOUS: usize = 256
pub const CURVE_XF_SIZE: usize = 264

pub const DEFERRED_DISP_PROTO: usize = 0
pub const DEFERRED_DISP_MESH_IDX: usize = 8
pub const DEFERRED_DISP_DISP_TID: usize = 12
pub const DEFERRED_DISP_EDGE_LENGTH: usize = 16
pub const DEFERRED_DISP_HAS_CTM: usize = 24
pub const DEFERRED_DISP_CTM: usize = 32
pub const DEFERRED_DISP_SIZE: usize = 288

pub const DEFERRED_PLY_PATH: usize = 0
pub const DEFERRED_PLY_CTM: usize = 32
pub const DEFERRED_PLY_PROTO: usize = 288
pub const DEFERRED_PLY_MESH_IDX: usize = 296
pub const DEFERRED_PLY_FLAGS: usize = 300
pub const DEFERRED_PLY_PENDING: usize = 304
pub const DEFERRED_PLY_SIZE: usize = 384

pub const DISP_ACCUM_CTX_POSITIONS: usize = 0
pub const DISP_ACCUM_CTX_NORMALS: usize = 8
pub const DISP_ACCUM_CTX_INDICES: usize = 16
pub const DISP_ACCUM_CTX_N_VERTICES: usize = 24
pub const DISP_ACCUM_CTX_FACES: usize = 32
pub const DISP_ACCUM_CTX_SIZE: usize = 40

pub const DISP_EDGE_SLOT_KEY: usize = 0
pub const DISP_EDGE_SLOT_VALUE: usize = 8
pub const DISP_EDGE_SLOT_SIZE: usize = 16

pub const DISP_EVAL_CTX_POSITIONS: usize = 0
pub const DISP_EVAL_CTX_NORMALS: usize = 8
pub const DISP_EVAL_CTX_UV: usize = 16
pub const DISP_EVAL_CTX_TEXTURES: usize = 24
pub const DISP_EVAL_CTX_TEXTURE_ID: usize = 32
pub const DISP_EVAL_CTX_SIZE: usize = 40

pub const DISP_JOB_CTX_SC: usize = 0
pub const DISP_JOB_CTX_ENTRIES: usize = 8
pub const DISP_JOB_CTX_ORDER: usize = 16
pub const DISP_JOB_CTX_RCS: usize = 24
pub const DISP_JOB_CTX_SIZE: usize = 32

pub const DISP_NORM_CTX_NORMALS: usize = 0
pub const DISP_NORM_CTX_SIZE: usize = 8

pub const DISP_STATE_P: usize = 0
pub const DISP_STATE_N: usize = 8
pub const DISP_STATE_UV: usize = 16
pub const DISP_STATE_NV: usize = 24
pub const DISP_STATE_VCAP: usize = 28
pub const DISP_STATE_I: usize = 32
pub const DISP_STATE_NT: usize = 40
pub const DISP_STATE_TCAP: usize = 44
pub const DISP_STATE_HT_SLOTS: usize = 48
pub const DISP_STATE_HT_CAP: usize = 56
pub const DISP_STATE_HT_CNT: usize = 64
pub const DISP_STATE_OOM_FLAG: usize = 72
pub const DISP_STATE_SIZE: usize = 80

pub const DISP_XFORM_CTX_POSITIONS: usize = 0
pub const DISP_XFORM_CTX_NORMALS: usize = 8
pub const DISP_XFORM_CTX_TRANSFORM: usize = 16
pub const DISP_XFORM_CTX_ACCUMULATED: usize = 24
pub const DISP_XFORM_CTX_SIZE: usize = 32

pub const ENV_COMP_CTX_DISTRIBUTION: usize = 0
pub const ENV_COMP_CTX_ROW_ACTIVE: usize = 8
pub const ENV_COMP_CTX_WIDTH: usize = 16
pub const ENV_COMP_CTX_AVERAGE: usize = 24
pub const ENV_COMP_CTX_SIZE: usize = 32

pub const ENV_PREP_CTX_DISTRIBUTION: usize = 0
pub const ENV_PREP_CTX_PIXELS: usize = 8
pub const ENV_PREP_CTX_IMAGE: usize = 16
pub const ENV_PREP_CTX_WIDTH: usize = 24
pub const ENV_PREP_CTX_CHANNELS: usize = 32
pub const ENV_PREP_CTX_MODE: usize = 40
pub const ENV_PREP_CTX_SIZE: usize = 48

pub const EXR_AUX_CTX_AUX: usize = 0
pub const EXR_AUX_CTX_RGBW: usize = 8
pub const EXR_AUX_CTX_BUF: usize = 16
pub const EXR_AUX_CTX_GB: usize = 24
pub const EXR_AUX_CTX_FP16: usize = 28
pub const EXR_AUX_CTX_CHANNELS: usize = 32
pub const EXR_AUX_CTX_Y0: usize = 36
pub const EXR_AUX_CTX_NT: usize = 40
pub const EXR_AUX_CTX_NB: usize = 48
pub const EXR_AUX_CTX_W64: usize = 56
pub const EXR_AUX_CTX_H64: usize = 64
pub const EXR_AUX_CTX_FULL: usize = 72
pub const EXR_AUX_CTX_LEFT: usize = 80
pub const EXR_AUX_CTX_ROW_BYTES: usize = 88
pub const EXR_AUX_CTX_CAPACITY: usize = 96
pub const EXR_AUX_CTX_SCALE: usize = 104
pub const EXR_AUX_CTX_DENOM: usize = 112
pub const EXR_AUX_CTX_SCRATCH: usize = 120
pub const EXR_AUX_CTX_OUT_CHUNKS: usize = 128
pub const EXR_AUX_CTX_OUT_LENS: usize = 136
pub const EXR_AUX_CTX_WAVE_START: usize = 144
pub const EXR_AUX_CTX_SIZE: usize = 152

pub const FILL_CURVE_CTX_PRIMS: usize = 0
pub const FILL_CURVE_CTX_CURVES: usize = 8
pub const FILL_CURVE_CTX_BASE: usize = 16
pub const FILL_CURVE_CTX_SIZE: usize = 24

pub const FILL_TRI_CTX_PRIMS: usize = 0
pub const FILL_TRI_CTX_OFFSETS: usize = 8
pub const FILL_TRI_CTX_MESHES: usize = 16
pub const FILL_TRI_CTX_BASE: usize = 20
pub const FILL_TRI_CTX_SIZE: usize = 24

pub const FILM_OPTIONS_WHITE_BALANCE: usize = 0
pub const FILM_OPTIONS_COLOR_SPACE: usize = 8
pub const FILM_OPTIONS_N_BUCKETS: usize = 16
pub const FILM_OPTIONS_WAVELENGTH_MIN: usize = 24
pub const FILM_OPTIONS_WAVELENGTH_MAX: usize = 32

pub const FILM_TO_IMG_CTX_PIXELS: usize = 0
pub const FILM_TO_IMG_CTX_SPLATS: usize = 8
pub const FILM_TO_IMG_CTX_OUTPUT: usize = 16
pub const FILM_TO_IMG_CTX_WHITE_BALANCE: usize = 24
pub const FILM_TO_IMG_CTX_FULL_WIDTH: usize = 32
pub const FILM_TO_IMG_CTX_CROP_WIDTH: usize = 40
pub const FILM_TO_IMG_CTX_X0: usize = 48
pub const FILM_TO_IMG_CTX_Y0: usize = 52
pub const FILM_TO_IMG_CTX_X1: usize = 56
pub const FILM_TO_IMG_CTX_INTEGRAL: usize = 64
pub const FILM_TO_IMG_CTX_SPLAT_SCALE: usize = 72
pub const FILM_TO_IMG_CTX_SIZE: usize = 80

pub const FILTER_SAMPLER_SLOT_STATE: usize = 0
pub const FILTER_SAMPLER_SLOT_KIND: usize = 4
pub const FILTER_SAMPLER_SLOT_RADIUS_X: usize = 8
pub const FILTER_SAMPLER_SLOT_RADIUS_Y: usize = 16
pub const FILTER_SAMPLER_SLOT_PARAM_A: usize = 24
pub const FILTER_SAMPLER_SLOT_PARAM_B: usize = 32
pub const FILTER_SAMPLER_SLOT_NX: usize = 40
pub const FILTER_SAMPLER_SLOT_NY: usize = 44
pub const FILTER_SAMPLER_SLOT_TABLE: usize = 48
pub const FILTER_SAMPLER_SLOT_SIZE: usize = 56

pub const G_PIXEL_ALBEDO: usize = 8
pub const G_PIXEL_GEOMETRY: usize = 32
pub const G_PIXEL_SAMPLES: usize = 136
pub const G_PIXEL_MEAN: usize = 144
pub const G_PIXEL_S: usize = 168
pub const G_PIXEL_SIZE: usize = 192

pub const HOT_BLP_P00: usize = 0
pub const HOT_BLP_P10: usize = 24
pub const HOT_BLP_P01: usize = 48
pub const HOT_BLP_P11: usize = 72
pub const HOT_BLP_SHAPE_ID: usize = 96
pub const HOT_BLP_ALPHA_TEX_ID: usize = 100
pub const HOT_BLP_FACE_INDEX: usize = 104
pub const HOT_BLP_FLAGS: usize = 108
pub const HOT_BLP_SIZE: usize = 112

pub const HOT_CURVE_SIZE: usize = 4

pub const IMAGE_MAPPING_OFFSET_U: usize = 128
pub const IMAGE_MAPPING_OFFSET_V: usize = 152
pub const IMAGE_MAPPING_KIND: usize = 176
pub const IMAGE_MAPPING_SIZE: usize = 192

pub const KD_NODE_FLAGS: usize = 0
pub const KD_NODE_SPLIT: usize = 8
pub const KD_NODE_SIZE: usize = 16

pub const KD_TODO_NODE: usize = 0
pub const KD_TODO_T_MIN: usize = 8
pub const KD_TODO_T_MAX: usize = 16
pub const KD_TODO_SIZE: usize = 24

pub const KD_TREE_NODES: usize = 0
pub const KD_TREE_N_NODES: usize = 8
pub const KD_TREE_CAP_NODES: usize = 12
pub const KD_TREE_PRIM_INDICES: usize = 16
pub const KD_TREE_N_INDICES: usize = 24
pub const KD_TREE_CAP_INDICES: usize = 28
pub const KD_TREE_PRIMS: usize = 32
pub const KD_TREE_N_PRIMS: usize = 40
pub const KD_TREE_WORLD_BOUNDS: usize = 48
pub const KD_TREE_SIZE: usize = 96

pub const LB_PRIM_INDEX: usize = 0
pub const LB_PRIM_BOUNDS: usize = 8
pub const LB_PRIM_SIZE: usize = 112

pub const LENS_ELEMENT_RADIUS: usize = 0
pub const LENS_ELEMENT_THICKNESS: usize = 8
pub const LENS_ELEMENT_ETA: usize = 16
pub const LENS_ELEMENT_APERTURE: usize = 24
pub const LENS_ELEMENT_SIZE: usize = 32

pub const LENS_STACK_ELEMENTS: usize = 0
pub const LENS_STACK_COUNT: usize = 1024
pub const LENS_STACK_REAR_Z: usize = 1032
pub const LENS_STACK_REAR_RADIUS: usize = 1040
pub const LENS_STACK_PUPIL_BOUNDS: usize = 1048
pub const LENS_STACK_FOCUS_DISTANCE: usize = 3096
pub const LENS_STACK_FILM_DIAGONAL: usize = 3104
pub const LENS_STACK_THICKNESS: usize = 3112
pub const LENS_STACK_MASK: usize = 3120
pub const LENS_STACK_MASK_WIDTH: usize = 3128
pub const LENS_STACK_MASK_HEIGHT: usize = 3132
pub const LENS_STACK_MASK_RADIUS: usize = 3136
pub const LENS_STACK_FRONT_Z: usize = 3144
pub const LENS_STACK_FRONT_APERTURE: usize = 3152
pub const LENS_STACK_FRONT_HEIGHT: usize = 3160
pub const LENS_STACK_FRONT_AREA: usize = 3168
pub const LENS_STACK_SIZE: usize = 3176

pub const LIGHT_BOUNDS_BOUNDS: usize = 0
pub const LIGHT_BOUNDS_SIZE: usize = 104

pub const LIGHT_BVH_DATA_PAIRS: usize = 0
pub const LIGHT_BVH_DATA_PAIRS_RAW: usize = 8
pub const LIGHT_BVH_DATA_N_PAIRS: usize = 16
pub const LIGHT_BVH_DATA_SINGLE_LIGHT_ID: usize = 20
pub const LIGHT_BVH_DATA_SIZE: usize = 24

pub const LIGHT_LE_SAMPLE_RADIANCE: usize = 0
pub const LIGHT_LE_SAMPLE_POINT: usize = 32
pub const LIGHT_LE_SAMPLE_DIRECTION: usize = 56
pub const LIGHT_LE_SAMPLE_NORMAL: usize = 80
pub const LIGHT_LE_SAMPLE_POSITION_PDF: usize = 104
pub const LIGHT_LE_SAMPLE_DIRECTION_PDF: usize = 112
pub const LIGHT_LE_SAMPLE_HAS_NORMAL: usize = 120
pub const LIGHT_LE_SAMPLE_VALID: usize = 124
pub const LIGHT_LE_SAMPLE_POSITION_ERROR: usize = 128
pub const LIGHT_LE_SAMPLE_UV: usize = 152
pub const LIGHT_LE_SAMPLE_SIZE: usize = 192

pub const LIGHT_PATH_CTX_SCENE: usize = 0
pub const LIGHT_PATH_CTX_POWER_SAMPLER: usize = 8
pub const LIGHT_PATH_CTX_CROP_SCALE: usize = 16
pub const LIGHT_PATH_CTX_PROJECTION: usize = 24
pub const LIGHT_PATH_CTX_SIZE: usize = 136

pub const LIGHT_SIBLING_PAIR_CX: usize = 0
pub const LIGHT_SIBLING_PAIR_CY: usize = 16
pub const LIGHT_SIBLING_PAIR_CZ: usize = 32
pub const LIGHT_SIBLING_PAIR_RAD2: usize = 48
pub const LIGHT_SIBLING_PAIR_RADIUS: usize = 64
pub const LIGHT_SIBLING_PAIR_WX: usize = 80
pub const LIGHT_SIBLING_PAIR_WY: usize = 96
pub const LIGHT_SIBLING_PAIR_WZ: usize = 112
pub const LIGHT_SIBLING_PAIR_COS_O: usize = 128
pub const LIGHT_SIBLING_PAIR_SIN_O: usize = 144
pub const LIGHT_SIBLING_PAIR_COS_E: usize = 160
pub const LIGHT_SIBLING_PAIR_PHI: usize = 176
pub const LIGHT_SIBLING_PAIR_TWO_SIDED: usize = 192
pub const LIGHT_SIBLING_PAIR_C0_CHILD: usize = 208
pub const LIGHT_SIBLING_PAIR_C1_CHILD: usize = 212
pub const LIGHT_SIBLING_PAIR_PAD: usize = 216
pub const LIGHT_SIBLING_PAIR_SIZE: usize = 240

pub const LINEAR_BVH_NODE_BOUNDS: usize = 0
pub const LINEAR_BVH_NODE_OFFSET: usize = 48
pub const LINEAR_BVH_NODE_COUNT: usize = 52
pub const LINEAR_BVH_NODE_AXIS: usize = 54
pub const LINEAR_BVH_NODE_SIZE: usize = 56

pub const LML_BYTE_BUF_DATA: usize = 0
pub const LML_BYTE_BUF_LENGTH: usize = 8
pub const LML_BYTE_BUF_SIZE: usize = 16

pub const LML_EXR_META56_FLAGS: usize = 0
pub const LML_EXR_META56_DATA_WINDOW: usize = 8
pub const LML_EXR_META56_DISPLAY_WINDOW: usize = 24
pub const LML_EXR_META56_CHROMATICITIES: usize = 40
pub const LML_EXR_META56_SIZE: usize = 84

pub const LML_EXR_METADATA_FULL_RESOLUTION: usize = 4
pub const LML_EXR_METADATA_DATA_WINDOW: usize = 8
pub const LML_EXR_METADATA_DISPLAY_WINDOW: usize = 24
pub const LML_EXR_METADATA_CHROMATICITIES: usize = 40
pub const LML_EXR_METADATA_RENDER_TIME: usize = 72
pub const LML_EXR_METADATA_SAMPLES_PER_PIXEL: usize = 76
pub const LML_EXR_METADATA_SIZE: usize = 84

pub const LML_IMAGE_WIDTH: usize = 0
pub const LML_IMAGE_HEIGHT: usize = 4
pub const LML_IMAGE_CHANNELS: usize = 8
pub const LML_IMAGE_FORMAT: usize = 12
pub const LML_IMAGE_ENCODING: usize = 16
pub const LML_IMAGE_COLOR_SPACE: usize = 20
pub const LML_IMAGE_PIXELS: usize = 24
pub const LML_IMAGE_SIZE: usize = 40

pub const LML_MIP_MAP_N_LEVELS: usize = 0
pub const LML_MIP_MAP_WRAP_MODE: usize = 4
pub const LML_MIP_MAP_FILTER_MODE: usize = 8
pub const LML_MIP_MAP_MAX_ANISOTROPY: usize = 12
pub const LML_MIP_MAP_LEVELS: usize = 16

pub const LML_PLY_TRI_QUAD_MESH_POSITIONS: usize = 8
pub const LML_PLY_TRI_QUAD_MESH_NORMALS: usize = 16
pub const LML_PLY_TRI_QUAD_MESH_UV: usize = 24
pub const LML_PLY_TRI_QUAD_MESH_N_TRIANGLES: usize = 32
pub const LML_PLY_TRI_QUAD_MESH_TRIANGLES: usize = 40
pub const LML_PLY_TRI_QUAD_MESH_N_QUADS: usize = 48
pub const LML_PLY_TRI_QUAD_MESH_QUADS: usize = 56
pub const LML_PLY_TRI_QUAD_MESH_FACES: usize = 72
pub const LML_PLY_TRI_QUAD_MESH_SIZE: usize = 80

pub const LML_RNG_STATE: usize = 0
pub const LML_RNG_INCREMENT: usize = 8

pub const MAJORANT_ITER_IS_DDA: usize = 0
pub const MAJORANT_ITER_CALLED: usize = 4
pub const MAJORANT_ITER_T_MIN: usize = 8
pub const MAJORANT_ITER_T_MAX: usize = 16
pub const MAJORANT_ITER_SIGMA_T: usize = 32
pub const MAJORANT_ITER_GRID_PTR: usize = 64
pub const MAJORANT_ITER_NEXT_T: usize = 72
pub const MAJORANT_ITER_DELTA_T: usize = 96
pub const MAJORANT_ITER_STEP: usize = 120
pub const MAJORANT_ITER_LIMIT: usize = 132
pub const MAJORANT_ITER_VOXEL: usize = 144
pub const MAJORANT_ITER_SIZE: usize = 160

pub const MBVH8_COLLAPSE_CTX_BIN_NODES: usize = 0
pub const MBVH8_COLLAPSE_CTX_SUB_INFO: usize = 8
pub const MBVH8_COLLAPSE_CTX_PRIMS: usize = 16
pub const MBVH8_COLLAPSE_CTX_MESHES: usize = 24
pub const MBVH8_COLLAPSE_CTX_CURVES: usize = 32
pub const MBVH8_COLLAPSE_CTX_FIN_MBVH: usize = 40
pub const MBVH8_COLLAPSE_CTX_FIN_TRI_VERTS: usize = 48
pub const MBVH8_COLLAPSE_CTX_FIN_TRI_BASE: usize = 56
pub const MBVH8_COLLAPSE_CTX_FIN_TRI_PRIMS: usize = 64
pub const MBVH8_COLLAPSE_CTX_FIN_HC: usize = 72
pub const MBVH8_COLLAPSE_CTX_FTASKS: usize = 80
pub const MBVH8_COLLAPSE_CTX_BASE_M: usize = 88
pub const MBVH8_COLLAPSE_CTX_BASE_T8: usize = 96
pub const MBVH8_COLLAPSE_CTX_BASE_T8T: usize = 104
pub const MBVH8_COLLAPSE_CTX_BASE_HC: usize = 112
pub const MBVH8_COLLAPSE_CTX_RES_IDX: usize = 120
pub const MBVH8_COLLAPSE_CTX_RES_META: usize = 128
pub const MBVH8_COLLAPSE_CTX_FIN_ALPHA_VERTS: usize = 136
pub const MBVH8_COLLAPSE_CTX_FIN_ALPHA_BASE: usize = 144
pub const MBVH8_COLLAPSE_CTX_FIN_ALPHA_LANES: usize = 152
pub const MBVH8_COLLAPSE_CTX_BASE_A: usize = 160
pub const MBVH8_COLLAPSE_CTX_BASE_AT: usize = 168
pub const MBVH8_COLLAPSE_CTX_FT_ORDER: usize = 176
pub const MBVH8_COLLAPSE_CTX_SHAPES: usize = 184
pub const MBVH8_COLLAPSE_CTX_HAS_TEX: usize = 192
pub const MBVH8_COLLAPSE_CTX_FIN_BLP: usize = 200
pub const MBVH8_COLLAPSE_CTX_BASE_BLP: usize = 208
pub const MBVH8_COLLAPSE_CTX_SIZE: usize = 216

pub const MBVH8_COUNT_CTX_BIN_NODES: usize = 0
pub const MBVH8_COUNT_CTX_SUB_INFO: usize = 8
pub const MBVH8_COUNT_CTX_FTASKS: usize = 16
pub const MBVH8_COUNT_CTX_CNT_M: usize = 24
pub const MBVH8_COUNT_CTX_CNT_T8: usize = 32
pub const MBVH8_COUNT_CTX_CNT_T8T: usize = 40
pub const MBVH8_COUNT_CTX_CNT_HC: usize = 48
pub const MBVH8_COUNT_CTX_CNT_A: usize = 56
pub const MBVH8_COUNT_CTX_CNT_AT: usize = 64
pub const MBVH8_COUNT_CTX_CNT_BLP: usize = 72
pub const MBVH8_COUNT_CTX_SIZE: usize = 80

pub const MBVH8_FRONTIER_COUNT: usize = 0
pub const MBVH8_FRONTIER_SLOTS: usize = 4
pub const MBVH8_FRONTIER_CHILDREN: usize = 8
pub const MBVH8_FRONTIER_SIZE: usize = 12

pub const MBVH8_HIT_STATE_TMAX: usize = 0
pub const MBVH8_HIT_STATE_WIN_KIND: usize = 8
pub const MBVH8_HIT_STATE_HIT: usize = 12
pub const MBVH8_HIT_STATE_WIN_MID: usize = 16
pub const MBVH8_HIT_STATE_WIN_TID: usize = 20
pub const MBVH8_HIT_STATE_WIN_B0: usize = 24
pub const MBVH8_HIT_STATE_WIN_B1: usize = 32
pub const MBVH8_HIT_STATE_WIN_B2: usize = 40
pub const MBVH8_HIT_STATE_WIN_CID: usize = 48
pub const MBVH8_HIT_STATE_WIN_S: usize = 56
pub const MBVH8_HIT_STATE_WIN_V: usize = 64
pub const MBVH8_HIT_STATE_WIN_HW: usize = 72
pub const MBVH8_HIT_STATE_WIN_NHIT: usize = 80
pub const MBVH8_HIT_STATE_C_RL: usize = 104
pub const MBVH8_HIT_STATE_CDIR: usize = 120
pub const MBVH8_HIT_STATE_RO: usize = 144
pub const MBVH8_HIT_STATE_RD: usize = 168
pub const MBVH8_HIT_STATE_WINNING: usize = 192
pub const MBVH8_HIT_STATE_LANE: usize = 196
pub const MBVH8_HIT_STATE_SIZE: usize = 200

pub const MBVH8_NODE_ORIGIN: usize = 0
pub const MBVH8_NODE_VALID_MASK_F: usize = 24
pub const MBVH8_NODE_SCALE: usize = 32
pub const MBVH8_NODE_PAD0: usize = 56
pub const MBVH8_NODE_QX: usize = 64
pub const MBVH8_NODE_QY: usize = 80
pub const MBVH8_NODE_QZ: usize = 96
pub const MBVH8_NODE_CHILD_IDX: usize = 112
pub const MBVH8_NODE_CHILD_META: usize = 144
pub const MBVH8_NODE_SIZE: usize = 160

pub const MBVH8_PACK_RAW_MBVH: usize = 0
pub const MBVH8_PACK_MBVH_NODES: usize = 8
pub const MBVH8_PACK_N_MBVH: usize = 16
pub const MBVH8_PACK_N_TRI8: usize = 20
pub const MBVH8_PACK_RAW_TRI8: usize = 24
pub const MBVH8_PACK_TRI8_VERTS: usize = 32
pub const MBVH8_PACK_TRI8_META_BASE: usize = 40
pub const MBVH8_PACK_TRI8_PRIMS: usize = 48
pub const MBVH8_PACK_INSTANCES: usize = 56
pub const MBVH8_PACK_N_INSTANCES: usize = 64
pub const MBVH8_PACK_TEXTURES: usize = 72
pub const MBVH8_PACK_RAW_HOT_CURVES: usize = 80
pub const MBVH8_PACK_HOT_CURVES: usize = 88
pub const MBVH8_PACK_N_HOT_CURVES: usize = 96
pub const MBVH8_PACK_RAW_ALPHA_VERTS: usize = 104
pub const MBVH8_PACK_ALPHA_VERTS: usize = 112
pub const MBVH8_PACK_ALPHA_META_BASE: usize = 120
pub const MBVH8_PACK_ALPHA_LANES: usize = 128
pub const MBVH8_PACK_N_ALPHA_BLKS: usize = 136
pub const MBVH8_PACK_RAW_HOT_BLPS: usize = 144
pub const MBVH8_PACK_HOT_BLPS: usize = 152
pub const MBVH8_PACK_N_HOT_BLPS: usize = 160
pub const MBVH8_PACK_CAP_FLAGS: usize = 164
pub const MBVH8_PACK_SIZE: usize = 168

pub const MBVH8_PAR_SCRATCH_TOP_CHILDREN: usize = 0
pub const MBVH8_PAR_SCRATCH_N_CHILDREN: usize = 8192
pub const MBVH8_PAR_SCRATCH_TOP_INDICES: usize = 9216
pub const MBVH8_PAR_SCRATCH_TASKS: usize = 17408
pub const MBVH8_PAR_SCRATCH_NODE_COUNTS: usize = 41984
pub const MBVH8_PAR_SCRATCH_TRI_COUNTS: usize = 50176
pub const MBVH8_PAR_SCRATCH_TRI_PRIM_COUNTS: usize = 58368
pub const MBVH8_PAR_SCRATCH_CURVE_COUNTS: usize = 66560
pub const MBVH8_PAR_SCRATCH_ALPHA_COUNTS: usize = 74752
pub const MBVH8_PAR_SCRATCH_ALPHA_PRIM_COUNTS: usize = 82944
pub const MBVH8_PAR_SCRATCH_NODE_BASE: usize = 91136
pub const MBVH8_PAR_SCRATCH_TRI_BASE: usize = 99328
pub const MBVH8_PAR_SCRATCH_TRI_PRIM_BASE: usize = 107520
pub const MBVH8_PAR_SCRATCH_CURVE_BASE: usize = 115712
pub const MBVH8_PAR_SCRATCH_ALPHA_BASE: usize = 123904
pub const MBVH8_PAR_SCRATCH_ALPHA_PRIM_BASE: usize = 132096
pub const MBVH8_PAR_SCRATCH_RESULT_INDICES: usize = 140288
pub const MBVH8_PAR_SCRATCH_RESULT_META: usize = 148480
pub const MBVH8_PAR_SCRATCH_TASK_ORDER: usize = 156672
pub const MBVH8_PAR_SCRATCH_TASK_WEIGHTS: usize = 164864
pub const MBVH8_PAR_SCRATCH_PATCH_COUNTS: usize = 173056
pub const MBVH8_PAR_SCRATCH_PATCH_BASE: usize = 181248
pub const MBVH8_PAR_SCRATCH_SIZE: usize = 189440

pub const MBVH8_STACK_ENTRY_INDEX: usize = 0
pub const MBVH8_STACK_ENTRY_METADATA: usize = 4
pub const MBVH8_STACK_ENTRY_FAR_T: usize = 8
pub const MBVH8_STACK_ENTRY_SIZE: usize = 16

pub const MBVH8_STACK_ENTRY_P_INDEX: usize = 0
pub const MBVH8_STACK_ENTRY_P_METADATA: usize = 4
pub const MBVH8_STACK_ENTRY_P_SIZE: usize = 8

pub const MEASURED_BSDF_VALID: usize = 0
pub const MEASURED_BSDF_N_THETA_H: usize = 4
pub const MEASURED_BSDF_N_THETA_D: usize = 8
pub const MEASURED_BSDF_N_PHI_D: usize = 12
pub const MEASURED_BSDF_ALPHA_U: usize = 16
pub const MEASURED_BSDF_ALPHA_V: usize = 24
pub const MEASURED_BSDF_BASE_RGB: usize = 32
pub const MEASURED_BSDF_PATH_COPY: usize = 56
pub const MEASURED_BSDF_RGL: usize = 64
pub const MEASURED_BSDF_SIZE: usize = 72

pub const MEASURED_SS_PRESET_ABSORPTION_R: usize = 8
pub const MEASURED_SS_PRESET_ABSORPTION_G: usize = 16
pub const MEASURED_SS_PRESET_ABSORPTION_B: usize = 24
pub const MEASURED_SS_PRESET_SCATTERING_R: usize = 32
pub const MEASURED_SS_PRESET_SCATTERING_G: usize = 40
pub const MEASURED_SS_PRESET_SCATTERING_B: usize = 48
pub const MEASURED_SS_PRESET_SIZE: usize = 56

pub const MED_BAKED_FLAGS: usize = 8
pub const MED_BAKED_SIGMA_A: usize = 32
pub const MED_BAKED_SIGMA_S: usize = 64
pub const MED_BAKED_LE: usize = 96
pub const MED_BAKED_SIGMA_A_GRID: usize = 128
pub const MED_BAKED_SIGMA_S_GRID: usize = 136
pub const MED_BAKED_LE_GRID: usize = 144
pub const MED_BAKED_NV_PARAMS: usize = 160
pub const MED_BAKED_NV_INVERSE_DIAGONAL: usize = 192
pub const MED_BAKED_NV_COLUMN0: usize = 224
pub const MED_BAKED_NV_COLUMN1: usize = 256
pub const MED_BAKED_NV_COLUMN2: usize = 288
pub const MED_BAKED_NV_TRANSLATION: usize = 320
pub const MED_BAKED_SIZE: usize = 352

pub const MED_RAY_CACHE_MODE: usize = 0
pub const MED_RAY_CACHE_EMISSION_MODE: usize = 4
pub const MED_RAY_CACHE_G: usize = 8
pub const MED_RAY_CACHE_LE_SCALE: usize = 16
pub const MED_RAY_CACHE_SIGMA_A: usize = 32
pub const MED_RAY_CACHE_SIGMA_S: usize = 64
pub const MED_RAY_CACHE_SIGMA_T: usize = 96
pub const MED_RAY_CACHE_LE: usize = 128
pub const MED_RAY_CACHE_DENSITY_ORIGIN: usize = 160
pub const MED_RAY_CACHE_DENSITY_DIRECTION: usize = 184
pub const MED_RAY_CACHE_TEMPERATURE_ORIGIN: usize = 208
pub const MED_RAY_CACHE_TEMPERATURE_DIRECTION: usize = 232
pub const MED_RAY_CACHE_TEMPERATURE_OFFSET: usize = 256
pub const MED_RAY_CACHE_TEMPERATURE_SCALE: usize = 264
pub const MED_RAY_CACHE_SIZE: usize = 288

pub const MIP_CACHE_ENTRY_PATH: usize = 0
pub const MIP_CACHE_ENTRY_WRAP: usize = 8
pub const MIP_CACHE_ENTRY_FMODE: usize = 12
pub const MIP_CACHE_ENTRY_MAX_ANISO: usize = 16
pub const MIP_CACHE_ENTRY_MM: usize = 24
pub const MIP_CACHE_ENTRY_USED: usize = 32
pub const MIP_CACHE_ENTRY_DECODE_OK: usize = 36
pub const MIP_CACHE_ENTRY_IS_LINEAR: usize = 40
pub const MIP_CACHE_ENTRY_GAMMA: usize = 48
pub const MIP_CACHE_ENTRY_SIZE: usize = 56

pub const MLT_BOOTSTRAP_SIZE: usize = 24

pub const MLT_BOOT_CTX_SCENE: usize = 0
pub const MLT_BOOT_CTX_POWER_SAMPLER: usize = 8
pub const MLT_BOOT_CTX_WEIGHTS: usize = 16
pub const MLT_BOOT_CTX_MAX_DEPTH: usize = 24
pub const MLT_BOOT_CTX_SIGMA: usize = 32
pub const MLT_BOOT_CTX_LARGE_STEP_PROBABILITY: usize = 40
pub const MLT_BOOT_CTX_SEED: usize = 48
pub const MLT_BOOT_CTX_HAS_INTERFACE: usize = 52
pub const MLT_BOOT_CTX_CAMERA_DIFFERENTIALS: usize = 56
pub const MLT_BOOT_CTX_SCALE: usize = 64
pub const MLT_BOOT_CTX_FALLBACK: usize = 72
pub const MLT_BOOT_CTX_SIZE: usize = 80

pub const MLT_CHAIN_CTX_SCENE: usize = 0
pub const MLT_CHAIN_CTX_POWER_SAMPLER: usize = 8
pub const MLT_CHAIN_CTX_DISTRIBUTION: usize = 16
pub const MLT_CHAIN_CTX_MAX_DEPTH: usize = 24
pub const MLT_CHAIN_CTX_CHAINS: usize = 32
pub const MLT_CHAIN_CTX_MUTATIONS: usize = 40
pub const MLT_CHAIN_CTX_SIGMA: usize = 48
pub const MLT_CHAIN_CTX_LARGE_STEP_PROBABILITY: usize = 56
pub const MLT_CHAIN_CTX_SEED: usize = 64
pub const MLT_CHAIN_CTX_HAS_INTERFACE: usize = 68
pub const MLT_CHAIN_CTX_CAMERA_DIFFERENTIALS: usize = 72
pub const MLT_CHAIN_CTX_SCALE: usize = 80
pub const MLT_CHAIN_CTX_FALLBACK: usize = 88
pub const MLT_CHAIN_CTX_SIZE: usize = 96

pub const MLT_PRIMARY_SAMPLE_VALUE: usize = 0
pub const MLT_PRIMARY_SAMPLE_LAST_MOD: usize = 8
pub const MLT_PRIMARY_SAMPLE_VALUE_BACKUP: usize = 16
pub const MLT_PRIMARY_SAMPLE_MOD_BACKUP: usize = 24
pub const MLT_PRIMARY_SAMPLE_SIZE: usize = 32

pub const MLT_SAMPLER_RNG: usize = 0
pub const MLT_SAMPLER_SIGMA: usize = 16
pub const MLT_SAMPLER_LARGE_STEP_PROB: usize = 24
pub const MLT_SAMPLER_STREAM_COUNT: usize = 32
pub const MLT_SAMPLER_X_PTR: usize = 40
pub const MLT_SAMPLER_X_LEN: usize = 48
pub const MLT_SAMPLER_X_CAP: usize = 52
pub const MLT_SAMPLER_CURRENT_ITER: usize = 56
pub const MLT_SAMPLER_LARGE_STEP: usize = 64
pub const MLT_SAMPLER_LAST_LARGE_STEP_ITER: usize = 72
pub const MLT_SAMPLER_STREAM_IDX: usize = 80
pub const MLT_SAMPLER_SAMPLE_IDX: usize = 84
pub const MLT_SAMPLER_SIZE: usize = 88

pub const MORTON_PRIM_PRIMITIVE: usize = 0
pub const MORTON_PRIM_MORTON: usize = 4
pub const MORTON_PRIM_OFFSET: usize = 8
pub const MORTON_PRIM_BOUNDS: usize = 16
pub const MORTON_PRIM_CENTROID: usize = 64
pub const MORTON_PRIM_SIZE: usize = 88

pub const NAMED_COORD_SYS_TRANSFORM: usize = 32
pub const NAMED_COORD_SYS_END_TRANSFORM: usize = 288
pub const NAMED_COORD_SYS_SIZE: usize = 544

pub const NVDB_MAJ_JOB_DENSITY: usize = 0
pub const NVDB_MAJ_JOB_GRID: usize = 8
pub const NVDB_MAJ_JOB_X0: usize = 16
pub const NVDB_MAJ_JOB_Y0: usize = 24
pub const NVDB_MAJ_JOB_Z0: usize = 32
pub const NVDB_MAJ_JOB_X1: usize = 40
pub const NVDB_MAJ_JOB_Y1: usize = 48
pub const NVDB_MAJ_JOB_Z1: usize = 56
pub const NVDB_MAJ_JOB_BRICK_X0: usize = 64
pub const NVDB_MAJ_JOB_BRICK_Y0: usize = 68
pub const NVDB_MAJ_JOB_BRICK_Z0: usize = 72
pub const NVDB_MAJ_JOB_BRICK_X1: usize = 76
pub const NVDB_MAJ_JOB_BRICK_Y1: usize = 80
pub const NVDB_MAJ_JOB_BRICK_Z1: usize = 84
pub const NVDB_MAJ_JOB_SIZE: usize = 88

pub const PATH_RENDER_CTX_SCENE: usize = 0
pub const PATH_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 8
pub const PATH_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 16
pub const PATH_RENDER_CTX_SIZE: usize = 112

pub const PBRT_ARENA_SIZE: usize = 32

pub const PBRT_BVH_NODES: usize = 0
pub const PBRT_BVH_N_NODES: usize = 8
pub const PBRT_BVH_PRIMS: usize = 16
pub const PBRT_BVH_N_PRIMS: usize = 24
pub const PBRT_BVH_MESHES: usize = 32
pub const PBRT_BVH_N_MESHES: usize = 40
pub const PBRT_BVH_WORLD_BOUNDS: usize = 48
pub const PBRT_BVH_SHAPES: usize = 96
pub const PBRT_BVH_N_SHAPES: usize = 104
pub const PBRT_BVH_CURVES: usize = 112
pub const PBRT_BVH_N_CURVES: usize = 120
pub const PBRT_BVH_KDTREE: usize = 128
pub const PBRT_BVH_SIZE: usize = 136

pub const PBRT_CAMERA_KIND: usize = 0
pub const PBRT_CAMERA_HAS_SCREEN_WINDOW: usize = 4
pub const PBRT_CAMERA_MOTION: usize = 8
pub const PBRT_CAMERA_RENDER_FROM_CAMERA: usize = 32
pub const PBRT_CAMERA_FOV: usize = 288
pub const PBRT_CAMERA_TAN_HALF_FOV: usize = 296
pub const PBRT_CAMERA_SCREEN_X0: usize = 304
pub const PBRT_CAMERA_SCREEN_X1: usize = 312
pub const PBRT_CAMERA_SCREEN_Y0: usize = 320
pub const PBRT_CAMERA_SCREEN_Y1: usize = 328
pub const PBRT_CAMERA_LENS_RADIUS: usize = 336
pub const PBRT_CAMERA_FOCAL_DISTANCE: usize = 344
pub const PBRT_CAMERA_SHUTTER_OPEN: usize = 352
pub const PBRT_CAMERA_SHUTTER_CLOSE: usize = 360
pub const PBRT_CAMERA_RES_X: usize = 368
pub const PBRT_CAMERA_RES_Y: usize = 372
pub const PBRT_CAMERA_MEDIUM_ID: usize = 376
pub const PBRT_CAMERA_RENDER_ORIGIN: usize = 384
pub const PBRT_CAMERA_SIZE: usize = 416

pub const PBRT_CAM_MIN_DIFF_DX_POSITION: usize = 0
pub const PBRT_CAM_MIN_DIFF_DY_POSITION: usize = 24
pub const PBRT_CAM_MIN_DIFF_DX_DIRECTION: usize = 48
pub const PBRT_CAM_MIN_DIFF_DY_DIRECTION: usize = 72
pub const PBRT_CAM_MIN_DIFF_SIZE: usize = 96

pub const PBRT_CURVE_CP0: usize = 0
pub const PBRT_CURVE_CP1: usize = 24
pub const PBRT_CURVE_CP2: usize = 48
pub const PBRT_CURVE_CP3: usize = 72
pub const PBRT_CURVE_W0: usize = 96
pub const PBRT_CURVE_W1: usize = 104
pub const PBRT_CURVE_U_MIN: usize = 112
pub const PBRT_CURVE_U_MAX: usize = 120
pub const PBRT_CURVE_N0: usize = 128
pub const PBRT_CURVE_N1: usize = 152
pub const PBRT_CURVE_NORM_ANGLE: usize = 176
pub const PBRT_CURVE_INV_SIN_NORM_ANGLE: usize = 184
pub const PBRT_CURVE_CURVE_TYPE: usize = 192
pub const PBRT_CURVE_MAT_ID: usize = 196
pub const PBRT_CURVE_AREA_LIGHT_ID: usize = 200
pub const PBRT_CURVE_REVERSE_ORIENT: usize = 204
pub const PBRT_CURVE_INSIDE_MED_ID: usize = 208
pub const PBRT_CURVE_OUTSIDE_MED_ID: usize = 212
pub const PBRT_CURVE_TRANSFORM: usize = 216
pub const PBRT_CURVE_SIZE: usize = 224

pub const PBRT_CURVE47_W0: usize = 96
pub const PBRT_CURVE47_SIZE: usize = 224

pub const PBRT_EMISSION_TABLE: usize = 8
pub const PBRT_EMISSION_LUMINANCE: usize = 16
pub const PBRT_EMISSION_PEAK: usize = 24
pub const PBRT_EMISSION_VALUES: usize = 32
pub const PBRT_EMISSION_SIZE: usize = 3800

pub const PBRT_EXR_CHANNEL_DESC_NAME: usize = 0
pub const PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE: usize = 8
pub const PBRT_EXR_CHANNEL_DESC_P_LINEAR: usize = 12
pub const PBRT_EXR_CHANNEL_DESC_SIZE: usize = 16

pub const PBRT_FILM_WIDTH: usize = 0
pub const PBRT_FILM_HEIGHT: usize = 4
pub const PBRT_FILM_X0: usize = 8
pub const PBRT_FILM_Y0: usize = 12
pub const PBRT_FILM_X1: usize = 16
pub const PBRT_FILM_Y1: usize = 20
pub const PBRT_FILM_IMAGING_RATIO: usize = 24
pub const PBRT_FILM_MAX_COMPONENT: usize = 32
pub const PBRT_FILM_FLAGS: usize = 40
pub const PBRT_FILM_PIXELS: usize = 48
pub const PBRT_FILM_SPLATS: usize = 56
pub const PBRT_FILM_PIXEL_FILTER: usize = 64
pub const PBRT_FILM_OPTIONS: usize = 104
pub const PBRT_FILM_AUX: usize = 144
pub const PBRT_FILM_SIZE: usize = 152

pub const PBRT_FILTER_KIND: usize = 0
pub const PBRT_FILTER_RADIUS_X: usize = 8
pub const PBRT_FILTER_RADIUS_Y: usize = 16
pub const PBRT_FILTER_PARAM_A: usize = 24
pub const PBRT_FILTER_PARAM_B: usize = 32
pub const PBRT_FILTER_SIZE: usize = 40

pub const PBRT_GFX_STATE_TRANSFORM: usize = 0
pub const PBRT_GFX_STATE_MATERIAL_ID: usize = 256
pub const PBRT_GFX_STATE_HAS_AREA_LIGHT: usize = 260
pub const PBRT_GFX_STATE_AREA_RADIANCE: usize = 264
pub const PBRT_GFX_STATE_AREA_SCALE: usize = 288
pub const PBRT_GFX_STATE_TWO_SIDED: usize = 296
pub const PBRT_GFX_STATE_REVERSE_ORIENTATION: usize = 300
pub const PBRT_GFX_STATE_INSIDE_MEDIUM: usize = 304
pub const PBRT_GFX_STATE_OUTSIDE_MEDIUM: usize = 308
pub const PBRT_GFX_STATE_RGB_SPACE: usize = 312
pub const PBRT_GFX_STATE_LIGHT_SOURCE: usize = 320
pub const PBRT_GFX_STATE_SOURCE_KIND: usize = 328
pub const PBRT_GFX_STATE_ACTIVE_TRANSFORMS: usize = 332
pub const PBRT_GFX_STATE_END_TRANSFORM: usize = 352
pub const PBRT_GFX_STATE_AREA_POWER: usize = 608
pub const PBRT_GFX_STATE_AREA_IMAGE: usize = 616
pub const PBRT_GFX_STATE_SIZE: usize = 640

pub const PBRT_IMAGE_WIDTH: usize = 0
pub const PBRT_IMAGE_HEIGHT: usize = 4
pub const PBRT_IMAGE_CHANNELS: usize = 8
pub const PBRT_IMAGE_FORMAT: usize = 12
pub const PBRT_IMAGE_ENCODING: usize = 16
pub const PBRT_IMAGE_COLOR_SPACE: usize = 20
pub const PBRT_IMAGE_PIXELS: usize = 24
pub const PBRT_IMAGE_BYTES: usize = 32
pub const PBRT_IMAGE_SIZE: usize = 40

pub const PBRT_INSTANCE_PROTOTYPE_BVH: usize = 0
pub const PBRT_INSTANCE_WORLD_FROM_OBJECT: usize = 32
pub const PBRT_INSTANCE_SWAPS_HANDEDNESS: usize = 288
pub const PBRT_INSTANCE_MOTION: usize = 296
pub const PBRT_INSTANCE_SIZE: usize = 320

pub const PBRT_LEX_BUFFER: usize = 0
pub const PBRT_LEX_LENGTH: usize = 8
pub const PBRT_LEX_POSITION: usize = 16
pub const PBRT_LEX_HAS_PEEK: usize = 24
pub const PBRT_LEX_PEEK_KIND: usize = 28
pub const PBRT_LEX_PEEK_BUFFER: usize = 32
pub const PBRT_LEX_PEEK_CAPACITY: usize = 40
pub const PBRT_LEX_PEEK_LENGTH: usize = 44
pub const PBRT_LEX_SIZE: usize = 48

pub const PBRT_LEX47_SIZE: usize = 48

pub const PBRT_LIGHT_KIND: usize = 0
pub const PBRT_LIGHT_RENDER_FROM_LIGHT: usize = 32
pub const PBRT_LIGHT_RGB: usize = 288
pub const PBRT_LIGHT_SCALE: usize = 312
pub const PBRT_LIGHT_POSITION_OR_DIRECTION: usize = 320
pub const PBRT_LIGHT_DIRECTION: usize = 344
pub const PBRT_LIGHT_P0: usize = 368
pub const PBRT_LIGHT_P1: usize = 376
pub const PBRT_LIGHT_MESH_ID: usize = 384
pub const PBRT_LIGHT_FLAGS: usize = 388
pub const PBRT_LIGHT_MEDIUM_ID: usize = 392
pub const PBRT_LIGHT_AUX: usize = 400
pub const PBRT_LIGHT_FULL_DISTRIBUTION: usize = 408
pub const PBRT_LIGHT_COMPENSATED_DISTRIBUTION: usize = 416
pub const PBRT_LIGHT_SCENE_CENTER: usize = 424
pub const PBRT_LIGHT_PHOTOMETRIC_PROXY: usize = 448
pub const PBRT_LIGHT_POLYNOMIAL: usize = 456
pub const PBRT_LIGHT_SPECTRUM_KIND: usize = 488
pub const PBRT_LIGHT_SPECTRUM_TABLE: usize = 496
pub const PBRT_LIGHT_SIZE: usize = 512

pub const PBRT_LIGHT_SAMPLER_KIND: usize = 0
pub const PBRT_LIGHT_SAMPLER_N_LIGHTS: usize = 4
pub const PBRT_LIGHT_SAMPLER_LIGHTS: usize = 8
pub const PBRT_LIGHT_SAMPLER_POWER: usize = 16
pub const PBRT_LIGHT_SAMPLER_BVH_DATA: usize = 48
pub const PBRT_LIGHT_SAMPLER_N_PAIRS: usize = 56
pub const PBRT_LIGHT_SAMPLER_INFINITE_INDICES: usize = 64
pub const PBRT_LIGHT_SAMPLER_N_INFINITE: usize = 72
pub const PBRT_LIGHT_SAMPLER_BIT_TRAILS: usize = 80
pub const PBRT_LIGHT_SAMPLER_TRAIL_DEPTHS: usize = 88
pub const PBRT_LIGHT_SAMPLER_INFINITE_FLAGS: usize = 96
pub const PBRT_LIGHT_SAMPLER_SIZE: usize = 104

pub const PBRT_MATERIAL_KIND: usize = 0
pub const PBRT_MATERIAL_TEXTURE0: usize = 4
pub const PBRT_MATERIAL_TEXTURE1: usize = 8
pub const PBRT_MATERIAL_TEXTURE2: usize = 12
pub const PBRT_MATERIAL_RGB0: usize = 16
pub const PBRT_MATERIAL_RGB1: usize = 40
pub const PBRT_MATERIAL_RGB2: usize = 64
pub const PBRT_MATERIAL_ROUGHNESS_U: usize = 88
pub const PBRT_MATERIAL_ROUGHNESS_V: usize = 96
pub const PBRT_MATERIAL_ETA: usize = 104
pub const PBRT_MATERIAL_PARAM0: usize = 112
pub const PBRT_MATERIAL_PARAM1: usize = 120
pub const PBRT_MATERIAL_REMAP_ROUGHNESS: usize = 128
pub const PBRT_MATERIAL_BAKED0: usize = 136
pub const PBRT_MATERIAL_BAKED1: usize = 168
pub const PBRT_MATERIAL_BAKED2: usize = 200
pub const PBRT_MATERIAL_BAKED3: usize = 232
pub const PBRT_MATERIAL_BAKED_FLAGS: usize = 264
pub const PBRT_MATERIAL_RGB_SPACES: usize = 272
pub const PBRT_MATERIAL_SEED: usize = 296
pub const PBRT_MATERIAL_SAMPLE_COUNT: usize = 300
pub const PBRT_MATERIAL_MAX_DEPTH: usize = 304
pub const PBRT_MATERIAL_TEXTURE3: usize = 308
pub const PBRT_MATERIAL_TEXTURE4: usize = 312
pub const PBRT_MATERIAL_LAYER_PARAMS: usize = 320
pub const PBRT_MATERIAL_LAYER_FLAGS: usize = 352
// PbrtSpectrumCurve starts with a next pointer and stores interleaved pairs inline.
pub const PBRT_CURVE_CHANNEL: usize = 8
pub const PBRT_CURVE_COUNT: usize = 12
pub const PBRT_CURVE_PAIRS: usize = 16
pub const PBRT_MATERIAL_SPECTRA: usize = 360
pub const PBRT_MATERIAL_SIZE: usize = 368

pub const PBRT_MEDIUM_KIND: usize = 0
pub const PBRT_MEDIUM_RENDER_FROM_MEDIUM: usize = 32
pub const PBRT_MEDIUM_BOUNDS: usize = 288
pub const PBRT_MEDIUM_SIGMA_A_RGB: usize = 336
pub const PBRT_MEDIUM_SIGMA_S_RGB: usize = 360
pub const PBRT_MEDIUM_LE_RGB: usize = 384
pub const PBRT_MEDIUM_SIGMA_SCALE: usize = 408
pub const PBRT_MEDIUM_LE_SCALE: usize = 416
pub const PBRT_MEDIUM_G: usize = 424
pub const PBRT_MEDIUM_TEMPERATURE_OFFSET: usize = 432
pub const PBRT_MEDIUM_TEMPERATURE_SCALE: usize = 440
pub const PBRT_MEDIUM_NX: usize = 448
pub const PBRT_MEDIUM_NY: usize = 452
pub const PBRT_MEDIUM_NZ: usize = 456
pub const PBRT_MEDIUM_DENSITY: usize = 464
pub const PBRT_MEDIUM_TEMPERATURE: usize = 472
pub const PBRT_MEDIUM_EMISSION_SCALE: usize = 480
pub const PBRT_MEDIUM_SIGMA_A_GRID: usize = 488
pub const PBRT_MEDIUM_SIGMA_S_GRID: usize = 496
pub const PBRT_MEDIUM_LE_GRID: usize = 504
pub const PBRT_MEDIUM_MAJORANT_GRID: usize = 512
pub const PBRT_MEDIUM_IS_EMISSIVE: usize = 520
pub const PBRT_MEDIUM_CLOUD_DENSITY: usize = 528
pub const PBRT_MEDIUM_CLOUD_WISPINESS: usize = 536
pub const PBRT_MEDIUM_CLOUD_FREQUENCY: usize = 544
pub const PBRT_MEDIUM_RGB_SPACES: usize = 552
pub const PBRT_MEDIUM_SIGMA_A_TABLE: usize = 576
pub const PBRT_MEDIUM_SIGMA_S_TABLE: usize = 584
pub const PBRT_MEDIUM_SIZE: usize = 608

pub const PBRT_MEDIUM47_KIND: usize = 0
pub const PBRT_MEDIUM47_RENDER_FROM_MEDIUM: usize = 32
pub const PBRT_MEDIUM47_BOUNDS: usize = 288
pub const PBRT_MEDIUM47_LE_RGB: usize = 384
pub const PBRT_MEDIUM47_SIGMA_SCALE: usize = 408
pub const PBRT_MEDIUM47_LE_SCALE: usize = 416
pub const PBRT_MEDIUM47_DENSITY: usize = 464
pub const PBRT_MEDIUM47_MAJORANT_GRID: usize = 512
pub const PBRT_MEDIUM47_IS_EMISSIVE: usize = 520
pub const PBRT_MEDIUM47_SIZE: usize = 608

pub const PBRT_MIP_MAP_FILTER_MODE: usize = 8
pub const PBRT_MIP_MAP_LEVELS: usize = 16
pub const PBRT_MIP_MAP_SIZE: usize = 24

pub const PBRT_NAMED_SPEC_ENTRY_NAME: usize = 0
pub const PBRT_NAMED_SPEC_ENTRY_VALUES: usize = 8
pub const PBRT_NAMED_SPEC_ENTRY_COUNT: usize = 16
pub const PBRT_NAMED_SPEC_ENTRY_NORMALIZATION: usize = 20
pub const PBRT_NAMED_SPEC_ENTRY_SIZE: usize = 24

pub const PBRT_NAME_ENTRY_NAME: usize = 0
pub const PBRT_NAME_ENTRY_ID: usize = 8
pub const PBRT_NAME_ENTRY_FNV1A_32: usize = 12
pub const PBRT_NAME_ENTRY_SIZE: usize = 16

pub const PBRT_NANO_VDB_ACCESSOR_GRID: usize = 0
pub const PBRT_NANO_VDB_ACCESSOR_SIZE: usize = 72

pub const PBRT_NANO_VDB_GRID_BUFFER: usize = 0
pub const PBRT_NANO_VDB_GRID_DATA_SIZE: usize = 8
pub const PBRT_NANO_VDB_GRID_GRID_TYPE: usize = 24
pub const PBRT_NANO_VDB_GRID_SIZE: usize = 112

pub const PBRT_NANO_VDB_GRID36_SIZE: usize = 168

pub const PBRT_PARAM_TYPE_KIND: usize = 0
pub const PBRT_PARAM_NAME: usize = 8
pub const PBRT_PARAM_COUNT: usize = 16
pub const PBRT_PARAM_FVALS: usize = 24
pub const PBRT_PARAM_IVALS: usize = 32
pub const PBRT_PARAM_SVAL: usize = 40
pub const PBRT_PARAM_STR2: usize = 48
pub const PBRT_PARAM_SIZE: usize = 56

pub const PBRT_PARAM_LIST_PARAMS: usize = 0
pub const PBRT_PARAM_LIST_COUNT: usize = 8
pub const PBRT_PARAM_LIST_CAP: usize = 12
pub const PBRT_PARAM_LIST_SIZE: usize = 16

pub const PBRT_PARAM_LIST47_SIZE: usize = 16

pub const PBRT_PARSE_CTX_CURRENT_DIR: usize = 8
pub const PBRT_PARSE_CTX_GRAPHICS_STACK: usize = 32
pub const PBRT_PARSE_CTX_GRAPHICS_DEPTH: usize = 40992
pub const PBRT_PARSE_CTX_TRANSFORM_STACK: usize = 41024
pub const PBRT_PARSE_CTX_TRANSFORM_DEPTH: usize = 57408
pub const PBRT_PARSE_CTX_NAMED_TEXTURES: usize = 57416
pub const PBRT_PARSE_CTX_N_TEXTURES: usize = 57424
pub const PBRT_PARSE_CTX_CAP_TEXTURES: usize = 57428
pub const PBRT_PARSE_CTX_NAMED_MATERIALS: usize = 57432
pub const PBRT_PARSE_CTX_N_MATERIALS: usize = 57440
pub const PBRT_PARSE_CTX_CAP_MATERIALS: usize = 57444
pub const PBRT_PARSE_CTX_NAMED_MEDIA: usize = 57448
pub const PBRT_PARSE_CTX_N_MEDIA: usize = 57456
pub const PBRT_PARSE_CTX_CAP_MEDIA: usize = 57460
pub const PBRT_PARSE_CTX_IN_WORLD: usize = 57464
pub const PBRT_PARSE_CTX_CAMERA_KIND: usize = 57468
pub const PBRT_PARSE_CTX_WORLD_FROM_CAMERA: usize = 57472
pub const PBRT_PARSE_CTX_CAMERA_FOV: usize = 57728
pub const PBRT_PARSE_CTX_LENS_RADIUS: usize = 57736
pub const PBRT_PARSE_CTX_FOCAL_DISTANCE: usize = 57744
pub const PBRT_PARSE_CTX_SHUTTER_OPEN: usize = 57752
pub const PBRT_PARSE_CTX_SHUTTER_CLOSE: usize = 57760
pub const PBRT_PARSE_CTX_CAMERA_MEDIUM: usize = 57768
pub const PBRT_PARSE_CTX_HAS_SCREEN_WINDOW: usize = 57772
pub const PBRT_PARSE_CTX_SCREEN_X0: usize = 57776
pub const PBRT_PARSE_CTX_SCREEN_X1: usize = 57784
pub const PBRT_PARSE_CTX_SCREEN_Y0: usize = 57792
pub const PBRT_PARSE_CTX_SCREEN_Y1: usize = 57800
pub const PBRT_PARSE_CTX_FILM_WIDTH: usize = 57808
pub const PBRT_PARSE_CTX_FILM_HEIGHT: usize = 57812
pub const PBRT_PARSE_CTX_HAS_CROP: usize = 57816
pub const PBRT_PARSE_CTX_CROP_X0: usize = 57824
pub const PBRT_PARSE_CTX_CROP_X1: usize = 57832
pub const PBRT_PARSE_CTX_CROP_Y0: usize = 57840
pub const PBRT_PARSE_CTX_CROP_Y1: usize = 57848
pub const PBRT_PARSE_CTX_HAS_PIXEL_BOUNDS: usize = 57856
pub const PBRT_PARSE_CTX_PIXEL_X0: usize = 57860
pub const PBRT_PARSE_CTX_PIXEL_X1: usize = 57864
pub const PBRT_PARSE_CTX_PIXEL_Y0: usize = 57868
pub const PBRT_PARSE_CTX_PIXEL_Y1: usize = 57872
pub const PBRT_PARSE_CTX_MAX_COMPONENT: usize = 57880
pub const PBRT_PARSE_CTX_FILM_FILTER: usize = 57888
pub const PBRT_PARSE_CTX_FILM_FLAGS: usize = 57928
pub const PBRT_PARSE_CTX_MLT_MUTATIONS_PER_PIXEL: usize = 57932
pub const PBRT_PARSE_CTX_INCLUDE_PATHS: usize = 57936
pub const PBRT_PARSE_CTX_IN_OBJECT_DEF: usize = 58448
pub const PBRT_PARSE_CTX_FILM_ISO: usize = 58456
pub const PBRT_PARSE_CTX_MIP_CACHE: usize = 58464
pub const PBRT_PARSE_CTX_N_MIP_MAPS: usize = 58472
pub const PBRT_PARSE_CTX_CAP_MIP_MAPS: usize = 58476
pub const PBRT_PARSE_CTX_CURRENT_PROTO: usize = 58480
pub const PBRT_PARSE_CTX_PLY_QUEUE: usize = 58488
pub const PBRT_PARSE_CTX_N_PLY: usize = 58496
pub const PBRT_PARSE_CTX_CAP_PLY: usize = 58500
pub const PBRT_PARSE_CTX_PARAM_ARENA: usize = 58504
pub const PBRT_PARSE_CTX_WHITE_BALANCE: usize = 58544
pub const PBRT_PARSE_CTX_DISPLACEMENT_QUEUE: usize = 58552
pub const PBRT_PARSE_CTX_N_DISPLACEMENTS: usize = 58560
pub const PBRT_PARSE_CTX_CAP_DISPLACEMENTS: usize = 58564
pub const PBRT_PARSE_CTX_MIP_HASH: usize = 58568
pub const PBRT_PARSE_CTX_MIP_HASH_CAPACITY: usize = 58576
pub const PBRT_PARSE_CTX_SENSOR_ID: usize = 58580
pub const PBRT_PARSE_CTX_COORDINATE_SYSTEMS: usize = 58584
pub const PBRT_PARSE_CTX_N_SYSTEMS: usize = 58592
pub const PBRT_PARSE_CTX_CAP_SYSTEMS: usize = 58596
pub const PBRT_PARSE_CTX_FILM_OPTIONS: usize = 58600
pub const PBRT_PARSE_CTX_DEFAULT_SEED: usize = 58640
pub const PBRT_PARSE_CTX_RENDER_ORIGIN: usize = 58648
pub const PBRT_PARSE_CTX_FILM_DIAGONAL: usize = 58672
pub const PBRT_PARSE_CTX_RENDER_SPACE: usize = 58680
pub const PBRT_PARSE_CTX_HAS_SAMPLER_SEED: usize = 58684
pub const PBRT_PARSE_CTX_HAS_SPPM_SEED: usize = 58685
pub const PBRT_PARSE_CTX_WORLD_FROM_RENDER: usize = 58688
pub const PBRT_PARSE_CTX_TRANSFORM_END_STACK: usize = 58944
pub const PBRT_PARSE_CTX_ACTIVE_TRANSFORMS: usize = 75328
pub const PBRT_PARSE_CTX_TRANSFORM_START_TIME: usize = 75584
pub const PBRT_PARSE_CTX_TRANSFORM_END_TIME: usize = 75592
pub const PBRT_PARSE_CTX_DISPLACEMENT_EDGE_SCALE: usize = 75600
pub const PBRT_PARSE_CTX_CAMERA_MOTION: usize = 75616
pub const PBRT_PARSE_CTX_CAMERA_LENS_PATH: usize = 75624
pub const PBRT_PARSE_CTX_CAMERA_ERROR: usize = 75632
pub const PBRT_PARSE_CTX_APERTURE_DIAMETER: usize = 75640
pub const PBRT_PARSE_CTX_FOCUS_DISTANCE: usize = 75648
pub const PBRT_PARSE_CTX_INTEGRATOR_LOCATION: usize = 75680
pub const PBRT_PARSE_CTX_CAMERA_APERTURE_PATH: usize = 75688
pub const PBRT_PARSE_CTX_CAMERA_LOCATION: usize = 75696
pub const PBRT_PARSE_CTX_SIZE: usize = 75712

pub const PBRT_PL_ARENA_BUF: usize = 0
pub const PBRT_PL_ARENA_CAP: usize = 8
pub const PBRT_PL_ARENA_USED: usize = 16
pub const PBRT_PL_ARENA_OVF: usize = 24
pub const PBRT_PL_ARENA_N_OVF: usize = 32
pub const PBRT_PL_ARENA_CAP_OVF: usize = 36
pub const PBRT_PL_ARENA_SIZE: usize = 40

pub const PBRT_PL_ARENA47_SIZE: usize = 40

pub const PBRT_PREPARED_BSDF_KIND: usize = 0
pub const PBRT_PREPARED_BSDF_FLAGS: usize = 4
pub const PBRT_PREPARED_BSDF_F0: usize = 8
pub const PBRT_PREPARED_BSDF_F1: usize = 16
pub const PBRT_PREPARED_BSDF_FRAME: usize = 24
pub const PBRT_PREPARED_BSDF_WO_LOCAL: usize = 96
pub const PBRT_PREPARED_BSDF_DISTRIBUTION0: usize = 120
pub const PBRT_PREPARED_BSDF_DISTRIBUTION1: usize = 136
pub const PBRT_PREPARED_BSDF_SPEC0: usize = 160
pub const PBRT_PREPARED_BSDF_SPEC1: usize = 192
pub const PBRT_PREPARED_BSDF_SPEC2: usize = 224
pub const PBRT_PREPARED_BSDF_MATERIAL: usize = 256
pub const PBRT_PREPARED_BSDF_COATING_G: usize = 264
pub const PBRT_PREPARED_BSDF_WO_PDF: usize = 272
pub const PBRT_PREPARED_BSDF_SIZE: usize = 320

pub const PBRT_PROC_TEX_DATA_TEX_A: usize = 0
pub const PBRT_PROC_TEX_DATA_TEX_B: usize = 4
pub const PBRT_PROC_TEX_DATA_TEX_C: usize = 8
pub const PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM: usize = 12
pub const PBRT_PROC_TEX_DATA_C0: usize = 16
pub const PBRT_PROC_TEX_DATA_C1: usize = 40
pub const PBRT_PROC_TEX_DATA_V10: usize = 64
pub const PBRT_PROC_TEX_DATA_V11: usize = 88
pub const PBRT_PROC_TEX_DATA_P0: usize = 112
pub const PBRT_PROC_TEX_DATA_P1: usize = 120
pub const PBRT_PROC_TEX_DATA_P2: usize = 128
pub const PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER: usize = 160
pub const PBRT_PROC_TEX_DATA_SIZE: usize = 352

pub const PBRT_PROC_TEX_DATA47_C0: usize = 16
pub const PBRT_PROC_TEX_DATA47_C1: usize = 40
pub const PBRT_PROC_TEX_DATA47_V10: usize = 64
pub const PBRT_PROC_TEX_DATA47_V11: usize = 88

pub const PBRT_PROTO_NAME: usize = 0
pub const PBRT_PROTO_MESHES: usize = 8
pub const PBRT_PROTO_N_MESHES: usize = 16
pub const PBRT_PROTO_CAP_MESHES: usize = 20
pub const PBRT_PROTO_SHAPES: usize = 24
pub const PBRT_PROTO_N_SHAPES: usize = 32
pub const PBRT_PROTO_CAP_SHAPES: usize = 36
pub const PBRT_PROTO_CURVES: usize = 40
pub const PBRT_PROTO_N_CURVES: usize = 48
pub const PBRT_PROTO_N_CURVE_PARENTS: usize = 52
pub const PBRT_PROTO_BVH: usize = 56
pub const PBRT_PROTO_LAST_TEXTURES: usize = 192
pub const PBRT_PROTO_IS_BUILT: usize = 200
pub const PBRT_PROTO_CHILDREN: usize = 208
pub const PBRT_PROTO_N_CHILDREN: usize = 216
pub const PBRT_PROTO_CAP_CHILDREN: usize = 220
pub const PBRT_PROTO_SIZE: usize = 224

pub const PBRT_PTEX_SIZE: usize = 112

pub const PBRT_RAY_DIFF_RY_ORIGIN: usize = 24
pub const PBRT_RAY_DIFF_RX_DIRECTION: usize = 48
pub const PBRT_RAY_DIFF_RY_DIRECTION: usize = 72
pub const PBRT_RAY_DIFF_SIZE: usize = 96

pub const PBRT_RNG_SIZE: usize = 16

pub const PBRT_SAMPLER_KIND: usize = 0
pub const PBRT_SAMPLER_SPP: usize = 4
pub const PBRT_SAMPLER_SEED: usize = 8
pub const PBRT_SAMPLER_PACKED: usize = 12
pub const PBRT_SAMPLER_INDEX: usize = 16
pub const PBRT_SAMPLER_DIMENSION: usize = 24
pub const PBRT_SAMPLER_PIXEL_X: usize = 28
pub const PBRT_SAMPLER_PIXEL_Y: usize = 32
pub const PBRT_SAMPLER_SAMPLE_INDEX: usize = 36
pub const PBRT_SAMPLER_RNG: usize = 40
pub const PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG: usize = 56
pub const PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER: usize = 60
pub const PBRT_SAMPLER_SOBOL_BLOCK: usize = 64
pub const PBRT_SAMPLER_ZSOBOL_KEY: usize = 128
pub const PBRT_SAMPLER_ZSOBOL_VALID: usize = 136
pub const PBRT_SAMPLER_ZSOBOL_PREFIX: usize = 144
pub const PBRT_SAMPLER_SIZE: usize = 656

pub const PBRT_SCENE_CAMERA: usize = 0
pub const PBRT_SCENE_FILM: usize = 416
pub const PBRT_SCENE_SAMPLER_KIND: usize = 568
pub const PBRT_SCENE_SPP: usize = 572
pub const PBRT_SCENE_INTEGRATOR_KIND: usize = 576
pub const PBRT_SCENE_MAX_DEPTH: usize = 580
pub const PBRT_SCENE_LIGHT_SAMPLER_KIND: usize = 584
pub const PBRT_SCENE_OUTPUT_FILENAME: usize = 592
pub const PBRT_SCENE_BASE_DIR: usize = 600
pub const PBRT_SCENE_MESHES: usize = 608
pub const PBRT_SCENE_N_MESHES: usize = 616
pub const PBRT_SCENE_CAP_MESHES: usize = 620
pub const PBRT_SCENE_TEXTURES: usize = 624
pub const PBRT_SCENE_N_TEXTURES: usize = 632
pub const PBRT_SCENE_CAP_TEXTURES: usize = 636
pub const PBRT_SCENE_MATERIALS: usize = 640
pub const PBRT_SCENE_N_MATERIALS: usize = 648
pub const PBRT_SCENE_CAP_MATERIALS: usize = 652
pub const PBRT_SCENE_LIGHTS: usize = 656
pub const PBRT_SCENE_N_LIGHTS: usize = 664
pub const PBRT_SCENE_CAP_LIGHTS: usize = 668
pub const PBRT_SCENE_BVH: usize = 672
pub const PBRT_SCENE_LIGHT_SAMPLER: usize = 808
pub const PBRT_SCENE_MEDIA: usize = 912
pub const PBRT_SCENE_N_MEDIA: usize = 920
pub const PBRT_SCENE_CAP_MEDIA: usize = 924
pub const PBRT_SCENE_CURVES: usize = 928
pub const PBRT_SCENE_N_CURVES: usize = 936
pub const PBRT_SCENE_N_CURVE_PARENTS: usize = 940
pub const PBRT_SCENE_SHAPES: usize = 944
pub const PBRT_SCENE_N_SHAPES: usize = 952
pub const PBRT_SCENE_CAP_SHAPES: usize = 956
pub const PBRT_SCENE_SEED: usize = 960
pub const PBRT_SCENE_USE_WAVEFRONT: usize = 964
pub const PBRT_SCENE_EXTRA_INT: usize = 968
pub const PBRT_SCENE_EXTRA_FLOAT: usize = 976
pub const PBRT_SCENE_IMAGES: usize = 984
pub const PBRT_SCENE_N_IMAGES: usize = 992
pub const PBRT_SCENE_CAP_IMAGES: usize = 996
pub const PBRT_SCENE_INFINITE_LIGHT_IDS: usize = 1000
pub const PBRT_SCENE_N_INFINITE_LIGHTS: usize = 1008
pub const PBRT_SCENE_ACCEL_KIND: usize = 1012
pub const PBRT_SCENE_ACCEL_AUX: usize = 1016
pub const PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED: usize = 1024
pub const PBRT_SCENE_LARGE_STEP_PROBABILITY: usize = 1032
pub const PBRT_SCENE_RANDOMIZATION: usize = 1040
pub const PBRT_SCENE_GRID_WIDTH: usize = 1044
pub const PBRT_SCENE_DISABLE_STRATIFIED_JITTER: usize = 1048
pub const PBRT_SCENE_DISABLED_JITTER_MASK: usize = 1052
pub const PBRT_SCENE_REGULARIZE: usize = 1056
pub const PBRT_SCENE_OPTIONS_SEED: usize = 1060
pub const PBRT_SCENE_INTEGRATOR_NAME: usize = 1088
pub const PBRT_SCENE_FUNCTION_NAME: usize = 1096
pub const PBRT_SCENE_FUNCTION_OUTPUT: usize = 1104
pub const PBRT_SCENE_FUNCTION_IMAGE: usize = 1112
pub const PBRT_SCENE_SIZE: usize = 1120

pub const PBRT_SCENE_AUX_INSTANCES: usize = 0
pub const PBRT_SCENE_AUX_N_INSTANCES: usize = 8
pub const PBRT_SCENE_AUX_CAP_INSTANCES: usize = 12
pub const PBRT_SCENE_AUX_PROTOTYPES: usize = 16
pub const PBRT_SCENE_AUX_N_PROTOTYPES: usize = 24
pub const PBRT_SCENE_AUX_CAP_PROTOTYPES: usize = 28
pub const PBRT_SCENE_AUX_PROTOTYPE_HASH: usize = 32
pub const PBRT_SCENE_AUX_HASH_CAPACITY: usize = 40
pub const PBRT_SCENE_AUX_CURVE_STORE: usize = 48
pub const PBRT_SCENE_AUX_SIZE: usize = 56

pub const PBRT_SENSOR_DESC_NAME: usize = 0
pub const PBRT_SENSOR_DESC_RED: usize = 8
pub const PBRT_SENSOR_DESC_GREEN: usize = 16
pub const PBRT_SENSOR_DESC_BLUE: usize = 24
pub const PBRT_SENSOR_DESC_SIZE: usize = 32

pub const PBRT_SHAPE_KIND: usize = 0
// Store the declaration order in the alignment gap before the transform.
pub const PBRT_SHAPE_ORDER: usize = 4
pub const PBRT_SHAPE_RENDER_FROM_OBJECT: usize = 32
pub const PBRT_SHAPE_P0: usize = 288
pub const PBRT_SHAPE_P1: usize = 296
pub const PBRT_SHAPE_P2: usize = 304
pub const PBRT_SHAPE_P3: usize = 312
pub const PBRT_SHAPE_P4: usize = 320
pub const PBRT_SHAPE_P5: usize = 328
pub const PBRT_SHAPE_EXTRA: usize = 336
pub const PBRT_SHAPE_MAT_ID: usize = 344
pub const PBRT_SHAPE_AREA_LIGHT_ID: usize = 348
pub const PBRT_SHAPE_REVERSE_ORIENT: usize = 352
pub const PBRT_SHAPE_SWAPS_HANDEDNESS: usize = 356
pub const PBRT_SHAPE_INSIDE_MED_ID: usize = 360
pub const PBRT_SHAPE_OUTSIDE_MED_ID: usize = 364
pub const PBRT_SHAPE_SIZE: usize = 384

pub const PBRT_STAT_SLOT_NAME: usize = 0
pub const PBRT_STAT_SLOT_KIND: usize = 8
pub const PBRT_STAT_SLOT_VALUE: usize = 16
pub const PBRT_STAT_SLOT_DENOMINATOR: usize = 24
pub const PBRT_STAT_SLOT_SIZE: usize = 32

pub const PBRT_TEXTURE_KIND: usize = 0
pub const PBRT_TEXTURE_FLAGS: usize = 4
pub const PBRT_TEXTURE_VALUE: usize = 8
pub const PBRT_TEXTURE_U_SCALE: usize = 32
pub const PBRT_TEXTURE_V_SCALE: usize = 40
pub const PBRT_TEXTURE_U_OFFSET: usize = 48
pub const PBRT_TEXTURE_V_OFFSET: usize = 56
pub const PBRT_TEXTURE_MIP_MAP: usize = 64
pub const PBRT_TEXTURE_EXTRA: usize = 72
pub const PBRT_TEXTURE_RGB_SPACE: usize = 80
pub const PBRT_TEXTURE_SIZE: usize = 88

pub const PBRT_TEXTURE47_EXTRA: usize = 72

pub const PBRT_THREAD_SIZE: usize = 24

pub const PBRT_TRI_MESH_N_VERTS: usize = 0
pub const PBRT_TRI_MESH_N_TRIS: usize = 4
pub const PBRT_TRI_MESH_POSITIONS: usize = 8
pub const PBRT_TRI_MESH_NORMALS: usize = 16
pub const PBRT_TRI_MESH_UV: usize = 24
pub const PBRT_TRI_MESH_INDICES: usize = 32
pub const PBRT_TRI_MESH_MAT_ID: usize = 40
pub const PBRT_TRI_MESH_AREA_LIGHT_BASE: usize = 44
pub const PBRT_TRI_MESH_REVERSE_ORIENT: usize = 48
pub const PBRT_TRI_MESH_INSIDE_MED_ID: usize = 52
pub const PBRT_TRI_MESH_OUTSIDE_MED_ID: usize = 56
// The low 31 bits hold a one-based declaration order. Zero denotes a raw mesh.
// A set high bit means indices[3*n_tris..4*n_tris] holds one face ID per triangle.
pub const PBRT_TRI_MESH_ORDER: usize = 60
pub const PBRT_TRI_MESH_SIZE: usize = 64

pub const PBRT_TRI_MESH_DATA_N_VERTS: usize = 0
pub const PBRT_TRI_MESH_DATA_N_TRIS: usize = 4
pub const PBRT_TRI_MESH_DATA_POSITIONS: usize = 8
pub const PBRT_TRI_MESH_DATA_NORMALS: usize = 16
pub const PBRT_TRI_MESH_DATA_UV: usize = 24
pub const PBRT_TRI_MESH_DATA_INDICES: usize = 32
pub const PBRT_TRI_MESH_DATA_SIZE: usize = 40

pub const PC2D_CDF_ROW_CTX_VALUES: usize = 0
pub const PC2D_CDF_ROW_CTX_WEIGHTS: usize = 8
pub const PC2D_CDF_ROW_CTX_CONDITIONAL_CDF: usize = 16
pub const PC2D_CDF_ROW_CTX_MARGINAL_WEIGHTS: usize = 24
pub const PC2D_CDF_ROW_CTX_CONDITIONAL_GUIDE: usize = 32
pub const PC2D_CDF_ROW_CTX_WIDTH: usize = 40
pub const PC2D_CDF_ROW_CTX_USE_GUIDE: usize = 44
pub const PC2D_CDF_ROW_CTX_SPAN_X: usize = 48
pub const PC2D_CDF_ROW_CTX_SIZE: usize = 56

pub const PC2D_PACK_CTX_PACKED: usize = 0
pub const PC2D_PACK_CTX_WEIGHTS: usize = 8
pub const PC2D_PACK_CTX_PIXELS: usize = 16
pub const PC2D_PACK_CTX_IMAGE: usize = 24
pub const PC2D_PACK_CTX_WIDTH: usize = 32
pub const PC2D_PACK_CTX_CHANNELS: usize = 40
pub const PC2D_PACK_CTX_MODE: usize = 48
pub const PC2D_PACK_CTX_SIZE: usize = 56

pub const PIECEWISE_CONSTANT1D_SIZE: usize = 48

pub const PIECEWISE_CONSTANT2D_NU: usize = 0
pub const PIECEWISE_CONSTANT2D_NV: usize = 4
pub const PIECEWISE_CONSTANT2D_INV_NU: usize = 8
pub const PIECEWISE_CONSTANT2D_INV_NV: usize = 16
pub const PIECEWISE_CONSTANT2D_MARG_PTR: usize = 24
pub const PIECEWISE_CONSTANT2D_COND_PTR: usize = 32
pub const PIECEWISE_CONSTANT2D_WEIGHTS: usize = 40
pub const PIECEWISE_CONSTANT2D_INTEGRAL: usize = 48
pub const PIECEWISE_CONSTANT2D_FLAGS: usize = 56
pub const PIECEWISE_CONSTANT2D_MARG_GUIDE: usize = 64
pub const PIECEWISE_CONSTANT2D_COND_GUIDE: usize = 72
pub const PIECEWISE_CONSTANT2D_PACKED_PIX: usize = 80
pub const PIECEWISE_CONSTANT2D_ROW_INTEGRALS: usize = 88
pub const PIECEWISE_CONSTANT2D_SIZE: usize = 96

pub const PL2D_WIDTH: usize = 0
pub const PL2D_HEIGHT: usize = 4
pub const PL2D_PATCH_X: usize = 8
pub const PL2D_PATCH_Y: usize = 16
pub const PL2D_INVERSE_PATCH_X: usize = 24
pub const PL2D_INVERSE_PATCH_Y: usize = 32
pub const PL2D_EVAL_SCALE: usize = 40
pub const PL2D_SLICE_SIZE: usize = 48
pub const PL2D_PARAMETER0_SIZE: usize = 52
pub const PL2D_PARAMETER1_SIZE: usize = 56
pub const PL2D_PARAMETER2_SIZE: usize = 60
pub const PL2D_STRIDE0: usize = 64
pub const PL2D_STRIDE1: usize = 68
pub const PL2D_STRIDE2: usize = 72
pub const PL2D_PARAMETERS0: usize = 80
pub const PL2D_PARAMETERS1: usize = 88
pub const PL2D_PARAMETERS2: usize = 96
pub const PL2D_VALUES: usize = 104
pub const PL2D_MARGINAL_CDF: usize = 112
pub const PL2D_CONDITIONAL_CDF: usize = 120
pub const PL2D_RESERVED0: usize = 128
pub const PL2D_RESERVED1: usize = 136
pub const PL2D_RESERVED2: usize = 144

pub const PLY_JOB_CTX_SCENE: usize = 0
pub const PLY_JOB_CTX_ENTRIES: usize = 8
pub const PLY_JOB_CTX_SIZE: usize = 16

pub const PORTAL_SIZE: usize = 96

pub const POWER_ALIAS_SUM: usize = 24

pub const PROTO_JOB_CTX_ENTRIES: usize = 0
pub const PROTO_JOB_CTX_TEXTURES: usize = 8
pub const PROTO_JOB_CTX_SIZE: usize = 16

pub const RGB_COLOR_SPACE_RED: usize = 0
pub const RGB_COLOR_SPACE_GREEN: usize = 16
pub const RGB_COLOR_SPACE_BLUE: usize = 32
pub const RGB_COLOR_SPACE_WHITE: usize = 48
pub const RGB_COLOR_SPACE_XYZ_FROM_RGB: usize = 64
pub const RGB_COLOR_SPACE_RGB_FROM_XYZ: usize = 136
pub const RGB_COLOR_SPACE_ILLUMINANT: usize = 208
pub const RGB_COLOR_SPACE_SPECTRUM_TABLE: usize = 216
pub const RGB_COLOR_SPACE_SIZE: usize = 224

pub const RGL_BSDF_DATA_ISOTROPIC: usize = 0
pub const RGL_BSDF_DATA_N_PHI: usize = 4
pub const RGL_BSDF_DATA_N_THETA: usize = 8
pub const RGL_BSDF_DATA_N_WAVELENGTHS: usize = 12
pub const RGL_BSDF_DATA_PHI: usize = 16
pub const RGL_BSDF_DATA_THETA: usize = 24
pub const RGL_BSDF_DATA_WAVELENGTHS: usize = 32
pub const RGL_BSDF_DATA_NDF: usize = 40
pub const RGL_BSDF_DATA_SIGMA: usize = 192
pub const RGL_BSDF_DATA_VNDF: usize = 344
pub const RGL_BSDF_DATA_LUMINANCE: usize = 496
pub const RGL_BSDF_DATA_SPECTRA: usize = 648
pub const RGL_BSDF_DATA_RESERVED0: usize = 800
pub const RGL_BSDF_DATA_RESERVED1: usize = 808
pub const RGL_BSDF_DATA_RESERVED2: usize = 816
pub const RGL_BSDF_DATA_RESERVED3: usize = 824
pub const RGL_BSDF_DATA_RESERVED4: usize = 832
pub const RGL_BSDF_DATA_RESERVED5: usize = 840
pub const RGL_BSDF_DATA_SIZE: usize = 848

pub const SAMPLED_WAVELENGTHS_LAMBDA: usize = 0
pub const SAMPLED_WAVELENGTHS_DENSITY: usize = 32
pub const SAMPLED_WAVELENGTHS_SIZE: usize = 64

pub const SIMPLE_RENDER_CTX_SCENE: usize = 0
pub const SIMPLE_RENDER_CTX_SCALE: usize = 8
pub const SIMPLE_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 16
pub const SIMPLE_RENDER_CTX_SIZE: usize = 112

pub const SPPM_BATCH_LOGS: usize = 8
pub const SPPM_BATCH_FIRST: usize = 16
pub const SPPM_BATCH_SIZE: usize = 24

pub const SPPM_BLOCK_HITS: usize = 8
pub const SPPM_BLOCK_SIZE: usize = 131080

pub const SPPM_BOUNDS_RED_BOUNDS: usize = 0
pub const SPPM_BOUNDS_RED_MAXIMUM_RADIUS: usize = 48
pub const SPPM_BOUNDS_RED_ANY_HIT: usize = 56
pub const SPPM_BOUNDS_RED_SIZE: usize = 96

pub const SPPM_CTX_SC: usize = 0
pub const SPPM_CTX_PIXELS: usize = 8
pub const SPPM_CTX_SHOOT_LS: usize = 16
pub const SPPM_CTX_GRID: usize = 24
pub const SPPM_CTX_ARENAS: usize = 32
pub const SPPM_CTX_N_ARENAS: usize = 40
pub const SPPM_CTX_X0: usize = 44
pub const SPPM_CTX_Y0: usize = 48
pub const SPPM_CTX_CW: usize = 52
pub const SPPM_CTX_CH: usize = 56
pub const SPPM_CTX_ITER: usize = 60
pub const SPPM_CTX_MAX_DEPTH: usize = 64
pub const SPPM_CTX_PHOTONS_PER_ITER: usize = 72
pub const SPPM_CTX_HASH_SIZE: usize = 80
pub const SPPM_CTX_GRID_BOUNDS: usize = 88
pub const SPPM_CTX_GRID_RES: usize = 136
pub const SPPM_CTX_PASS_SWL: usize = 160
pub const SPPM_CTX_SEED: usize = 224
pub const SPPM_CTX_ACCS: usize = 232
pub const SPPM_CTX_B_RED: usize = 240
pub const SPPM_CTX_NPIX: usize = 248
pub const SPPM_CTX_B_CHUNKS: usize = 256
pub const SPPM_CTX_RGB_MAT: usize = 288
pub const SPPM_CTX_X1: usize = 384
pub const SPPM_CTX_FULL_W: usize = 388
pub const SPPM_CTX_FULL_H: usize = 392
pub const SPPM_CTX_FILM_PIX: usize = 408
pub const SPPM_CTX_RHO: usize = 416
pub const SPPM_CTX_VP_DIFFS: usize = 448
pub const SPPM_CTX_PROJECTION: usize = 456
pub const SPPM_CTX_SIZE: usize = 576
pub const TEXTURE_DIFFS_SIZE: usize = 104

pub const SPPM_DEPOSIT_SIZE: usize = 32

pub const SPPM_GRID_NODE_NEXT: usize = 0
pub const SPPM_GRID_NODE_PIDX: usize = 8
pub const SPPM_GRID_NODE_X: usize = 12
pub const SPPM_GRID_NODE_Y: usize = 16
pub const SPPM_GRID_NODE_Z: usize = 20
pub const SPPM_GRID_NODE_SIZE: usize = 24

pub const SPPM_PHOTON_ACC_RADIANCE: usize = 0
pub const SPPM_PHOTON_ACC_COUNT: usize = 24
pub const SPPM_PHOTON_ACC_SIZE: usize = 32

pub const SPPM_PIXEL_RADIUS: usize = 0
pub const SPPM_PIXEL_LD: usize = 8
pub const SPPM_PIXEL_TAU: usize = 32
pub const SPPM_PIXEL_N: usize = 56
pub const SPPM_PIXEL_VP_VALID: usize = 64
pub const SPPM_PIXEL_VP_P: usize = 72
pub const SPPM_PIXEL_VP_WO: usize = 96
pub const SPPM_PIXEL_VP_NS: usize = 120
pub const SPPM_PIXEL_VP_DPDU: usize = 144
pub const SPPM_PIXEL_VP_UV: usize = 168
pub const SPPM_PIXEL_VP_MAT_ID: usize = 184
pub const SPPM_PIXEL_VP_BETA: usize = 192
pub const SPPM_PIXEL_VP_TRI_IDX: usize = 224
pub const SPPM_PIXEL_VP_HERO: usize = 228
pub const SPPM_PIXEL_SIZE: usize = 256

pub const SQUARE_MATRIX3_ELEMENTS: usize = 0
pub const SQUARE_MATRIX3_SIZE: usize = 72

pub const SQUARE_MATRIX4_ROWS: usize = 0
pub const SQUARE_MATRIX4_SIZE: usize = 128

pub const SRGB_CONV_CTX_PIXELS: usize = 0
pub const SRGB_CONV_CTX_MATRIX: usize = 8
pub const SRGB_CONV_CTX_WIDTH: usize = 16
pub const SRGB_CONV_CTX_CHANNELS: usize = 24
pub const SRGB_CONV_CTX_FORMAT: usize = 32
pub const SRGB_CONV_CTX_SIZE: usize = 40

pub const SUB_INFO_CTX_NODES: usize = 0
pub const SUB_INFO_CTX_SUB_INFO: usize = 8
pub const SUB_INFO_CTX_PRIMS: usize = 16
pub const SUB_INFO_CTX_MESHES: usize = 24
pub const SUB_INFO_CTX_TASKS: usize = 32
pub const SUB_INFO_CTX_HAS_TEXTURES: usize = 40
pub const SUB_INFO_CTX_SHAPES: usize = 48
pub const SUB_INFO_CTX_SIZE: usize = 56

pub const SUB_INFO_TASK_START: usize = 0
pub const SUB_INFO_TASK_END: usize = 4
pub const SUB_INFO_TASK_SIZE: usize = 8

pub const SURFACE_INTERACTION_P: usize = 0
pub const SURFACE_INTERACTION_ERROR: usize = 24
pub const SURFACE_INTERACTION_WO: usize = 48
pub const SURFACE_INTERACTION_NORMAL: usize = 72
pub const SURFACE_INTERACTION_SHADING_NORMAL: usize = 96
pub const SURFACE_INTERACTION_DPDU: usize = 120
pub const SURFACE_INTERACTION_DPDV: usize = 144
pub const SURFACE_INTERACTION_UV: usize = 168
pub const SURFACE_INTERACTION_T: usize = 184
pub const SURFACE_INTERACTION_MATERIAL: usize = 192
pub const SURFACE_INTERACTION_LIGHT: usize = 196
pub const SURFACE_INTERACTION_MESH: usize = 200
pub const SURFACE_INTERACTION_FACE: usize = 204
pub const SURFACE_INTERACTION_INSIDE: usize = 208
pub const SURFACE_INTERACTION_OUTSIDE: usize = 212
pub const SURFACE_INTERACTION_DNDU: usize = 216
pub const SURFACE_INTERACTION_DNDV: usize = 240
pub const SURFACE_INTERACTION_SHADING_DPDU: usize = 264
pub const SURFACE_INTERACTION_SHADING_DPDV: usize = 288
pub const SURFACE_INTERACTION_SIZE: usize = 312

pub const SWAP_JOB_FIRST: usize = 0
pub const SWAP_JOB_SECOND: usize = 4
pub const SWAP_JOB_COUNT: usize = 8
pub const SWAP_JOB_SIZE: usize = 12

pub const SWAP_RANGE_START: usize = 0
pub const SWAP_RANGE_LENGTH: usize = 4
pub const SWAP_RANGE_SIZE: usize = 8

pub const TENSOR_FIELD_INFO_FOUND: usize = 0
pub const TENSOR_FIELD_INFO_NDIM: usize = 4
pub const TENSOR_FIELD_INFO_DTYPE: usize = 8
pub const TENSOR_FIELD_INFO_OFFSET: usize = 16
pub const TENSOR_FIELD_INFO_SHAPE: usize = 24
pub const TENSOR_FIELD_INFO_SIZE: usize = 64

pub const TEX_JOB_CTX_ENTRIES: usize = 0
pub const TEX_JOB_CTX_LIVE_IDS: usize = 8
pub const TEX_JOB_CTX_SIZE: usize = 16

pub const TOP_BOUNDS_CTX_PRIMS: usize = 0
pub const TOP_BOUNDS_CTX_START: usize = 8
pub const TOP_BOUNDS_CTX_END: usize = 12
pub const TOP_BOUNDS_CTX_N_SLICES: usize = 16
pub const TOP_BOUNDS_CTX_OUTPUTS: usize = 24
pub const TOP_BOUNDS_CTX_SIZE: usize = 32

pub const TOP_BOUNDS_OUT_BOUNDS_MIN: usize = 0
pub const TOP_BOUNDS_OUT_BOUNDS_MAX: usize = 32
pub const TOP_BOUNDS_OUT_CENTROID_MIN: usize = 64
pub const TOP_BOUNDS_OUT_CENTROID_MAX: usize = 96
pub const TOP_BOUNDS_OUT_SIZE: usize = 128

pub const TOP_BUCKET_CTX_PRIMS: usize = 0
pub const TOP_BUCKET_CTX_START: usize = 8
pub const TOP_BUCKET_CTX_END: usize = 12
pub const TOP_BUCKET_CTX_N_SLICES: usize = 16
pub const TOP_BUCKET_CTX_DIMENSION: usize = 20
pub const TOP_BUCKET_CTX_CENTROID_MIN: usize = 24
pub const TOP_BUCKET_CTX_INVERSE_EXTENT: usize = 32
pub const TOP_BUCKET_CTX_OUTPUTS: usize = 40
pub const TOP_BUCKET_CTX_SIZE: usize = 48

pub const TOP_BUCKET_SLICE_BOUNDS_MIN: usize = 0
pub const TOP_BUCKET_SLICE_BOUNDS_MAX: usize = 384
pub const TOP_BUCKET_SLICE_COUNT: usize = 768
pub const TOP_BUCKET_SLICE_SIZE: usize = 832

pub const TOP_HOARE_CTX_BPRIMS: usize = 0
pub const TOP_HOARE_CTX_CHUNK_START: usize = 8
pub const TOP_HOARE_CTX_LEFT_CNT: usize = 16
pub const TOP_HOARE_CTX_DIM: usize = 24
pub const TOP_HOARE_CTX_SPLIT_THRESH2: usize = 32
pub const TOP_HOARE_CTX_P_OUTS: usize = 40
pub const TOP_HOARE_CTX_SIZE: usize = 48

pub const TOP_MED_CTX_BPRIMS: usize = 0
pub const TOP_MED_CTX_TOP_NODES: usize = 8
pub const TOP_MED_CTX_MED_IDS: usize = 16
pub const TOP_MED_CTX_MED_OK: usize = 24
pub const TOP_MED_CTX_BASE_ID: usize = 32
pub const TOP_MED_CTX_SIZE: usize = 40

pub const TOP_NODE_BMIN: usize = 0
pub const TOP_NODE_BMAX: usize = 32
pub const TOP_NODE_C2MIN: usize = 64
pub const TOP_NODE_C2MAX: usize = 96
pub const TOP_NODE_LEFT: usize = 128
pub const TOP_NODE_RIGHT: usize = 132
pub const TOP_NODE_AXIS: usize = 136
pub const TOP_NODE_START: usize = 140
pub const TOP_NODE_END: usize = 144
pub const TOP_NODE_DEPTH: usize = 148
pub const TOP_NODE_DST_OFF: usize = 152
pub const TOP_NODE_IN_SCRATCH: usize = 156
pub const TOP_NODE_SIZE: usize = 160

pub const TOP_PART_OUT_LBMN: usize = 0
pub const TOP_PART_OUT_LBMX: usize = 32
pub const TOP_PART_OUT_LC2MN: usize = 64
pub const TOP_PART_OUT_LC2MX: usize = 96
pub const TOP_PART_OUT_RBMN: usize = 128
pub const TOP_PART_OUT_RBMX: usize = 160
pub const TOP_PART_OUT_RC2MN: usize = 192
pub const TOP_PART_OUT_RC2MX: usize = 224
pub const TOP_PART_OUT_SIZE: usize = 256

pub const TOP_SWAP_CTX_PRIMS: usize = 0
pub const TOP_SWAP_CTX_JOBS: usize = 8
pub const TOP_SWAP_CTX_SIZE: usize = 16

pub const TRANSFORM_MATRIX: usize = 0
pub const TRANSFORM_INVERSE: usize = 128
pub const TRANSFORM_SIZE: usize = 256

pub const TREE_PROBE_SIZE: usize = 40

pub const TRI8_VERTS_V0: usize = 0
pub const TRI8_VERTS_V1: usize = 192
pub const TRI8_VERTS_V2: usize = 384
pub const TRI8_VERTS_SIZE: usize = 576

pub const TRI_RAY_PREP_KX: usize = 0
pub const TRI_RAY_PREP_KY: usize = 8
pub const TRI_RAY_PREP_KZ: usize = 16
pub const TRI_RAY_PREP_OX: usize = 64
pub const TRI_RAY_PREP_OY: usize = 128
pub const TRI_RAY_PREP_OZ: usize = 192
pub const TRI_RAY_PREP_SX: usize = 256
pub const TRI_RAY_PREP_SY: usize = 320
pub const TRI_RAY_PREP_SZ: usize = 384
pub const TRI_RAY_PREP_SIZE: usize = 448

pub const VEC2F_SIZE: usize = 16

pub const VEC3F_X: usize = 0
pub const VEC3F_Y: usize = 8
pub const VEC3F_Z: usize = 16
pub const VEC3F_SIZE: usize = 24

pub const VISIBLE_GEOMETRY: usize = 8
pub const VISIBLE_RHO: usize = 128
pub const VISIBLE_SIZE: usize = 160

pub const VOLPATH_RENDER_CTX_SCENE: usize = 0
pub const VOLPATH_RENDER_CTX_HAS_INTERFACE: usize = 8
pub const VOLPATH_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 16
pub const VOLPATH_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 24
pub const VOLPATH_RENDER_CTX_WORKER_ACCUMULATORS: usize = 120
pub const VOLPATH_RENDER_CTX_SCATTER_ERROR: usize = 128
pub const VOLPATH_RENDER_CTX_SIZE: usize = 136

pub const VOLPATH_SSS_OUT_RADIANCE: usize = 0
pub const VOLPATH_SSS_OUT_BETA: usize = 32
pub const VOLPATH_SSS_OUT_RU: usize = 64
pub const VOLPATH_SSS_OUT_RL: usize = 96
pub const VOLPATH_SSS_OUT_WI: usize = 128
pub const VOLPATH_SSS_OUT_VALID: usize = 152
pub const VOLPATH_SSS_OUT_SIZE: usize = 160

pub const VOLPATH_WORKER_ACC_DIRECT: usize = 0
pub const VOLPATH_WORKER_ACC_TOTAL: usize = 72
pub const VOLPATH_WORKER_ACC_MEDIUM: usize = 144
pub const VOLPATH_WORKER_ACC_SIZE: usize = 192

pub const WF_HIT_ITEM_PATH_ID: usize = 0
pub const WF_HIT_ITEM_ORIGIN: usize = 8
pub const WF_HIT_ITEM_DIRECTION: usize = 32
pub const WF_HIT_ITEM_MEDIUM: usize = 56
pub const WF_HIT_ITEM_HIT: usize = 60
pub const WF_HIT_ITEM_INTERACTION: usize = 64
pub const WF_HIT_ITEM_SIZE: usize = 376

pub const WF_PATH_STATE_PIXEL_X: usize = 0
pub const WF_PATH_STATE_PIXEL_Y: usize = 4
pub const WF_PATH_STATE_FILTER_WEIGHT: usize = 8
pub const WF_PATH_STATE_TIME: usize = 16
pub const WF_PATH_STATE_WAVELENGTHS: usize = 32
pub const WF_PATH_STATE_RADIANCE: usize = 96
pub const WF_PATH_STATE_BETA: usize = 128
pub const WF_PATH_STATE_RU: usize = 160
pub const WF_PATH_STATE_RL: usize = 192
pub const WF_PATH_STATE_ETA_SCALE: usize = 224
pub const WF_PATH_STATE_FLAGS: usize = 232
pub const WF_PATH_STATE_DEPTH: usize = 236
pub const WF_PATH_STATE_NON_SPECULAR: usize = 240
pub const WF_PATH_STATE_PREVIOUS_P: usize = 248
pub const WF_PATH_STATE_PREVIOUS_N: usize = 272
pub const WF_PATH_STATE_RAY_DIFFERENTIALS: usize = 296
pub const WF_PATH_STATE_SAMPLER: usize = 320
pub const WF_PATH_STATE_VISIBLE: usize = 992
pub const WF_PATH_STATE_PREVIOUS_NS: usize = 1152
pub const WF_PATH_STATE_CAMERA_WEIGHT: usize = 1176
pub const WF_PATH_STATE_PREVIOUS_ORIGIN: usize = 1184
pub const WF_PATH_STATE_SIZE: usize = 1216

pub const WF_POOL_CTX_SCENE: usize = 0
pub const WF_POOL_CTX_HAS_INTERFACE: usize = 8
pub const WF_POOL_CTX_X0: usize = 12
pub const WF_POOL_CTX_Y0: usize = 16
pub const WF_POOL_CTX_X1: usize = 20
pub const WF_POOL_CTX_Y1: usize = 24
pub const WF_POOL_CTX_TILE_SIZE: usize = 28
pub const WF_POOL_CTX_HORIZONTAL_TILES: usize = 32
pub const WF_POOL_CTX_TOTAL_TILES: usize = 36
pub const WF_POOL_CTX_NEXT_TILE: usize = 40
pub const WF_POOL_CTX_DIFFERENTIAL_SCALE: usize = 48
pub const WF_POOL_CTX_CAMERA_DIFFERENTIALS: usize = 56
pub const WF_POOL_CTX_SIZE: usize = 152

pub const WF_RAY_ITEM_PATH_ID: usize = 0
pub const WF_RAY_ITEM_ORIGIN: usize = 8
pub const WF_RAY_ITEM_DIRECTION: usize = 32
pub const WF_RAY_ITEM_MEDIUM: usize = 56
pub const WF_RAY_ITEM_SIZE: usize = 64

pub const WF_SHADOW_ITEM_PATH_ID: usize = 0
pub const WF_SHADOW_ITEM_ORIGIN: usize = 8
pub const WF_SHADOW_ITEM_DIRECTION: usize = 32
pub const WF_SHADOW_ITEM_TIME: usize = 56
pub const WF_SHADOW_ITEM_MEDIUM: usize = 64
pub const WF_SHADOW_ITEM_NUMERATOR: usize = 96
pub const WF_SHADOW_ITEM_RU: usize = 128
pub const WF_SHADOW_ITEM_TOTAL_LIGHT_PDF: usize = 160
pub const WF_SHADOW_ITEM_SCATTERING_PDF: usize = 168
pub const WF_SHADOW_ITEM_IS_DELTA: usize = 176
pub const WF_SHADOW_ITEM_DEPTH: usize = 180
pub const WF_SHADOW_ITEM_SIZE: usize = 192
