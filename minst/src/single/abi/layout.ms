// Byte offsets in the native scene and acceleration records.
pub const ALPHA_LANE_MESH_ID: usize = 0
pub const ALPHA_LANE_TRI_IDX: usize = 4
pub const ALPHA_LANE_ALPHA_TID: usize = 8
pub const ALPHA_LANE_U0: usize = 12
pub const ALPHA_LANE_V0: usize = 16
pub const ALPHA_LANE_U1: usize = 20
pub const ALPHA_LANE_V1: usize = 24
pub const ALPHA_LANE_U2: usize = 28
pub const ALPHA_LANE_V2: usize = 32
pub const ALPHA_LANE_SIZE: usize = 36

pub const AR_HOSEK_SKY_MODEL_STATE_CONFIGS: usize = 0
pub const AR_HOSEK_SKY_MODEL_STATE_RADIANCES: usize = 792
pub const AR_HOSEK_SKY_MODEL_STATE_TURBIDITY: usize = 880
pub const AR_HOSEK_SKY_MODEL_STATE_SOLAR_RADIUS: usize = 888
pub const AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SKY: usize = 896
pub const AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SUN: usize = 984
pub const AR_HOSEK_SKY_MODEL_STATE_ALBEDO: usize = 1072
pub const AR_HOSEK_SKY_MODEL_STATE_ELEVATION: usize = 1080
pub const AR_HOSEK_SKY_MODEL_STATE_SIZE: usize = 1088

pub const BDPT_CAMERA_WI_SAMPLE_WEIGHT: usize = 0
pub const BDPT_CAMERA_WI_SAMPLE_WI: usize = 4
pub const BDPT_CAMERA_WI_SAMPLE_PDF: usize = 16
pub const BDPT_CAMERA_WI_SAMPLE_RASTER: usize = 20
pub const BDPT_CAMERA_WI_SAMPLE_LENS: usize = 28
pub const BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL: usize = 40
pub const BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF: usize = 52
pub const BDPT_CAMERA_WI_SAMPLE_SIZE: usize = 56

pub const BDPT_RENDER_CTX_SCENE: usize = 0
pub const BDPT_RENDER_CTX_POWER_SAMPLER: usize = 8
pub const BDPT_RENDER_CTX_HAS_INTERFACE: usize = 16
pub const BDPT_RENDER_CTX_SPLAT_SCALE: usize = 20
pub const BDPT_RENDER_CTX_STRATEGIES: usize = 24
pub const BDPT_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 32
pub const BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 36
pub const BDPT_RENDER_CTX_SIZE: usize = 88

pub const BDPT_VERTEX_KIND: usize = 0
pub const BDPT_VERTEX_DELTA: usize = 4
pub const BDPT_VERTEX_TIME: usize = 8
pub const BDPT_VERTEX_ORTHO_AREA: usize = 12
pub const BDPT_VERTEX_BETA: usize = 16
pub const BDPT_VERTEX_PDF_FORWARD: usize = 32
pub const BDPT_VERTEX_PDF_REVERSE: usize = 36
pub const BDPT_VERTEX_POSITION: usize = 40
pub const BDPT_VERTEX_POSITION_ERROR: usize = 52
pub const BDPT_VERTEX_WO: usize = 64
pub const BDPT_VERTEX_GEOMETRIC_NORMAL: usize = 76
pub const BDPT_VERTEX_SHADING_NORMAL: usize = 88
pub const BDPT_VERTEX_DPDU: usize = 100
pub const BDPT_VERTEX_UV: usize = 112
pub const BDPT_VERTEX_MATERIAL_ID: usize = 120
pub const BDPT_VERTEX_LIGHT_ID: usize = 124
pub const BDPT_VERTEX_ON_SURFACE: usize = 128
pub const BDPT_VERTEX_IS_INFINITE: usize = 132
pub const BDPT_VERTEX_REGULARIZE: usize = 136
pub const BDPT_VERTEX_TRIANGLE: usize = 140
pub const BDPT_VERTEX_TEXTURE_DIFFERENTIALS: usize = 144
pub const BDPT_VERTEX_MEDIUM_INSIDE: usize = 192
pub const BDPT_VERTEX_MEDIUM_OUTSIDE: usize = 196
pub const BDPT_VERTEX_PHASE_G: usize = 200
pub const BDPT_VERTEX_SIZE: usize = 208
// Camera and light vertices share one stack buffer.
pub const BDPT_LOCAL_PATH_BYTES: usize = 2 * 64 * 208

pub const BFS_LEVEL_CTX_CHUNK_START: usize = 0
pub const BFS_LEVEL_CTX_CUR_TRIS: usize = 8
pub const BFS_LEVEL_CTX_PTS: usize = 16
pub const BFS_LEVEL_CTX_SPLITS: usize = 24
pub const BFS_LEVEL_CTX_CHUNK_DONE: usize = 32
pub const BFS_LEVEL_CTX_CHUNK_SPLIT: usize = 40
pub const BFS_LEVEL_CTX_RENDER_FROM_OBJECT: usize = 48
pub const BFS_LEVEL_CTX_FORCE_STOP: usize = 56
pub const BFS_LEVEL_CTX_MAX_DIST: usize = 60
pub const BFS_LEVEL_CTX_OUT_TRIS: usize = 64
pub const BFS_LEVEL_CTX_DONE_OFF: usize = 72
pub const BFS_LEVEL_CTX_HT: usize = 80
pub const BFS_LEVEL_CTX_HT_MASK: usize = 88
pub const BFS_LEVEL_CTX_SPLIT_SLOTS: usize = 96
pub const BFS_LEVEL_CTX_CHUNK_NEW_EDGES: usize = 104
pub const BFS_LEVEL_CTX_OOM_FLAG: usize = 112
pub const BFS_LEVEL_CTX_P_DATA: usize = 120
pub const BFS_LEVEL_CTX_N_DATA: usize = 128
pub const BFS_LEVEL_CTX_UV_DATA: usize = 136
pub const BFS_LEVEL_CTX_BASE_VERT: usize = 144
pub const BFS_LEVEL_CTX_NEW_VERT_OFF: usize = 152
pub const BFS_LEVEL_CTX_NEXT_TRIS: usize = 160
pub const BFS_LEVEL_CTX_SPLIT_OFF: usize = 168
pub const BFS_LEVEL_CTX_SPLIT_FLAGS: usize = 176
pub const BFS_LEVEL_CTX_SIZE: usize = 184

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
pub const BILINEAR_PATCH_DATA_P01: usize = 12
pub const BILINEAR_PATCH_DATA_P10: usize = 24
pub const BILINEAR_PATCH_DATA_P11: usize = 36
pub const BILINEAR_PATCH_DATA_N00: usize = 48
pub const BILINEAR_PATCH_DATA_N01: usize = 60
pub const BILINEAR_PATCH_DATA_N10: usize = 72
pub const BILINEAR_PATCH_DATA_N11: usize = 84
pub const BILINEAR_PATCH_DATA_UV00: usize = 96
pub const BILINEAR_PATCH_DATA_UV01: usize = 104
pub const BILINEAR_PATCH_DATA_UV10: usize = 112
pub const BILINEAR_PATCH_DATA_UV11: usize = 120
pub const BILINEAR_PATCH_DATA_HAS_NORMALS: usize = 128
pub const BILINEAR_PATCH_DATA_HAS_UV: usize = 132
pub const BILINEAR_PATCH_DATA_SIZE: usize = 136

pub const BOUNDS2F_SIZE: usize = 16

pub const BOUNDS3F_SIZE: usize = 24

pub const BSSRDF_TABLE_G: usize = 0
pub const BSSRDF_TABLE_ETA: usize = 4
pub const BSSRDF_TABLE_N_RHO: usize = 8
pub const BSSRDF_TABLE_N_RADIUS: usize = 12
pub const BSSRDF_TABLE_RHO_SAMPLES: usize = 16
pub const BSSRDF_TABLE_RADIUS_SAMPLES: usize = 416
pub const BSSRDF_TABLE_PROFILE: usize = 672
pub const BSSRDF_TABLE_RHO_EFF: usize = 26272
pub const BSSRDF_TABLE_PROFILE_CDF: usize = 26672
pub const BSSRDF_TABLE_SIZE: usize = 52272

pub const BSSRDF_TABLE_NODE_TBL: usize = 8

pub const BUCKET_WEIGHT: usize = 8
pub const BUCKET_SPLAT: usize = 16
pub const BUCKET_SIZE: usize = 24

pub const BVH_BUILD_PRIM_PMIN_MID: usize = 0
pub const BVH_BUILD_PRIM_PMAX_TID: usize = 16
pub const BVH_BUILD_PRIM_SIZE: usize = 32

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

pub const CHAR_READER_DESCRIPTOR: usize = 0
pub const CHAR_READER_BUFFER: usize = 8
pub const CHAR_READER_POSITION: usize = 16
pub const CHAR_READER_LENGTH: usize = 20
pub const CHAR_READER_PUSHBACK: usize = 24
pub const CHAR_READER_SIZE: usize = 32

pub const CURVE_HEAD_SIZE: usize = 64

pub const CURVE_PAGES_COUNT: usize = 8
pub const CURVE_PAGES_CAPACITY: usize = 12
pub const CURVE_PAGES_SIZE: usize = 16

pub const CURVE_PARENT_METADATA: usize = 64
pub const CURVE_PARENT_FIRST: usize = 88
pub const CURVE_PARENT_DEPTH: usize = 92
pub const CURVE_PARENT_RIBBON_ID: usize = 96
pub const CURVE_PARENT_OWNED: usize = 104
pub const CURVE_PARENT_SIZE: usize = 112

pub const CURVE_RAY_PREP_LENGTH: usize = 0
pub const CURVE_RAY_PREP_ORIGIN: usize = 20
pub const CURVE_RAY_PREP_RAY_DIRECTION: usize = 32
pub const CURVE_RAY_PREP_SIZE: usize = 44

pub const CURVE_RIBBON_SIZE: usize = 32

pub const CURVE_STORE_COUNT: usize = 48
pub const CURVE_STORE_TRANSFORMS: usize = 56
pub const CURVE_STORE_SIZE: usize = 64

pub const CURVE_XF_PREVIOUS: usize = 128
pub const CURVE_XF_SIZE: usize = 136

pub const CWD_LIST_CTX_ENTRIES: usize = 0
pub const CWD_LIST_CTX_COUNT: usize = 8
pub const CWD_LIST_CTX_CAPACITY: usize = 12
pub const CWD_LIST_CTX_OUT_OF_MEMORY: usize = 16
pub const CWD_LIST_CTX_SIZE: usize = 24

pub const CY_HAIR_SEGMENTS: usize = 0
pub const CY_HAIR_POINTS: usize = 8
pub const CY_HAIR_THICKNESSES: usize = 16
pub const CY_HAIR_TRANSPARENCIES: usize = 24
pub const CY_HAIR_COLORS: usize = 32
pub const CY_HAIR_STRAND_OFFSETS: usize = 40
pub const CY_HAIR_FLAGS: usize = 48
pub const CY_HAIR_NUM_STRANDS: usize = 52
pub const CY_HAIR_TOTAL_POINTS: usize = 56
pub const CY_HAIR_DEFAULT_SEGMENTS: usize = 60
pub const CY_HAIR_DEFAULT_THICKNESS: usize = 64
pub const CY_HAIR_SIZE: usize = 72

pub const DEFERRED_DISP_PROTO: usize = 0
pub const DEFERRED_DISP_MESH_IDX: usize = 8
pub const DEFERRED_DISP_DISP_TID: usize = 12
pub const DEFERRED_DISP_EDGE_LENGTH: usize = 16
pub const DEFERRED_DISP_HAS_CTM: usize = 20
pub const DEFERRED_DISP_CTM: usize = 32
pub const DEFERRED_DISP_SIZE: usize = 160

pub const DEFERRED_PLY_PATH: usize = 0
pub const DEFERRED_PLY_CTM: usize = 16
pub const DEFERRED_PLY_PROTO: usize = 144
pub const DEFERRED_PLY_MESH_IDX: usize = 152
pub const DEFERRED_PLY_FLAGS: usize = 156
pub const DEFERRED_PLY_PENDING: usize = 160
pub const DEFERRED_PLY_SIZE: usize = 240

pub const DFT_CTX_POWER_SPECTRUM: usize = 0
pub const DFT_CTX_POINTS: usize = 8
pub const DFT_CTX_RESOLUTION: usize = 16
pub const DFT_CTX_COUNT: usize = 20
pub const DFT_CTX_SIZE: usize = 24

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

pub const EQUI_CTX_SOURCE: usize = 0
pub const EQUI_CTX_DESTINATION: usize = 8
pub const EQUI_CTX_CDF: usize = 16
pub const EQUI_CTX_RESOLUTION: usize = 24
pub const EQUI_CTX_SIZE: usize = 32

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
pub const FILM_OPTIONS_WAVELENGTH_MIN: usize = 20
pub const FILM_OPTIONS_WAVELENGTH_MAX: usize = 24

pub const FILM_TO_IMG_CTX_PIXELS: usize = 0
pub const FILM_TO_IMG_CTX_SPLATS: usize = 8
pub const FILM_TO_IMG_CTX_OUTPUT: usize = 16
pub const FILM_TO_IMG_CTX_WHITE_BALANCE: usize = 24
pub const FILM_TO_IMG_CTX_FULL_WIDTH: usize = 32
pub const FILM_TO_IMG_CTX_CROP_WIDTH: usize = 40
pub const FILM_TO_IMG_CTX_X0: usize = 48
pub const FILM_TO_IMG_CTX_Y0: usize = 52
pub const FILM_TO_IMG_CTX_X1: usize = 56
pub const FILM_TO_IMG_CTX_INTEGRAL: usize = 60
pub const FILM_TO_IMG_CTX_SPLAT_SCALE: usize = 64
pub const FILM_TO_IMG_CTX_SIZE: usize = 72

pub const FILTER_SAMPLER_SLOT_STATE: usize = 0
pub const FILTER_SAMPLER_SLOT_KIND: usize = 4
pub const FILTER_SAMPLER_SLOT_RADIUS_X: usize = 8
pub const FILTER_SAMPLER_SLOT_RADIUS_Y: usize = 12
pub const FILTER_SAMPLER_SLOT_PARAM_A: usize = 16
pub const FILTER_SAMPLER_SLOT_PARAM_B: usize = 20
pub const FILTER_SAMPLER_SLOT_NX: usize = 24
pub const FILTER_SAMPLER_SLOT_NY: usize = 28
pub const FILTER_SAMPLER_SLOT_TABLE: usize = 32
pub const FILTER_SAMPLER_SLOT_SIZE: usize = 40

pub const G_PIXEL_ALBEDO: usize = 8
pub const G_PIXEL_GEOMETRY: usize = 32
pub const G_PIXEL_SAMPLES: usize = 88
pub const G_PIXEL_MEAN: usize = 96
pub const G_PIXEL_S: usize = 108
pub const G_PIXEL_SIZE: usize = 120

pub const HOT_BLP_P00: usize = 0
pub const HOT_BLP_P10: usize = 12
pub const HOT_BLP_P01: usize = 24
pub const HOT_BLP_P11: usize = 36
pub const HOT_BLP_SHAPE_ID: usize = 48
pub const HOT_BLP_ALPHA_TEX_ID: usize = 52
pub const HOT_BLP_FACE_INDEX: usize = 56
pub const HOT_BLP_FLAGS: usize = 60
pub const HOT_BLP_SIZE: usize = 64

pub const HOT_CURVE_SIZE: usize = 4

pub const IMAGE_MAPPING_OFFSET_U: usize = 64
pub const IMAGE_MAPPING_OFFSET_V: usize = 76
pub const IMAGE_MAPPING_KIND: usize = 88
pub const IMAGE_MAPPING_SIZE: usize = 96

pub const IMG_META_CS_ID: usize = 0
pub const IMG_META_HAS_FULL_RES: usize = 4
pub const IMG_META_FULL_W: usize = 8
pub const IMG_META_FULL_H: usize = 12
pub const IMG_META_HAS_PIXEL_BOUNDS: usize = 16
pub const IMG_META_XMIN: usize = 20
pub const IMG_META_YMIN: usize = 24
pub const IMG_META_XMAX_EXCL: usize = 28
pub const IMG_META_YMAX_EXCL: usize = 32
pub const IMG_META_HAS_RENDER_TIME: usize = 36
pub const IMG_META_RENDER_TIME: usize = 40
pub const IMG_META_HAS_SPP: usize = 44
pub const IMG_META_SPP: usize = 48
pub const IMG_META_HAS_MSE: usize = 52
pub const IMG_META_MSE: usize = 56
pub const IMG_META_CUSTOM_CHROMA: usize = 60
// Bit 0 marks worldToCamera and bit 1 marks worldToNDC. Both matrices are m44f.
pub const IMG_META_TRANSFORMS: usize = 92
pub const IMG_META_WORLD_TO_CAMERA: usize = 96
pub const IMG_META_WORLD_TO_NDC: usize = 160
pub const IMG_META_SIZE: usize = 224

pub const KD_NODE_FLAGS: usize = 0
pub const KD_NODE_SPLIT: usize = 4
pub const KD_NODE_SIZE: usize = 8

pub const KD_TODO_NODE: usize = 0
pub const KD_TODO_T_MIN: usize = 4
pub const KD_TODO_T_MAX: usize = 8
pub const KD_TODO_SIZE: usize = 12

pub const KD_TREE_NODES: usize = 0
pub const KD_TREE_N_NODES: usize = 8
pub const KD_TREE_CAP_NODES: usize = 12
pub const KD_TREE_PRIM_INDICES: usize = 16
pub const KD_TREE_N_INDICES: usize = 24
pub const KD_TREE_CAP_INDICES: usize = 28
pub const KD_TREE_PRIMS: usize = 32
pub const KD_TREE_N_PRIMS: usize = 40
pub const KD_TREE_WORLD_BOUNDS: usize = 44
pub const KD_TREE_SIZE: usize = 72

pub const LB_PRIM_INDEX: usize = 0
pub const LB_PRIM_BOUNDS: usize = 4
pub const LB_PRIM_SIZE: usize = 56

pub const LENS_ELEMENT_RADIUS: usize = 0
pub const LENS_ELEMENT_THICKNESS: usize = 4
pub const LENS_ELEMENT_ETA: usize = 8
pub const LENS_ELEMENT_APERTURE: usize = 12
pub const LENS_ELEMENT_SIZE: usize = 16

pub const LENS_STACK_ELEMENTS: usize = 0
pub const LENS_STACK_COUNT: usize = 512
pub const LENS_STACK_REAR_Z: usize = 516
pub const LENS_STACK_REAR_RADIUS: usize = 520
pub const LENS_STACK_PUPIL_BOUNDS: usize = 524
pub const LENS_STACK_FOCUS_DISTANCE: usize = 1548
pub const LENS_STACK_FILM_DIAGONAL: usize = 1552
pub const LENS_STACK_THICKNESS: usize = 1556
pub const LENS_STACK_MASK: usize = 1560
pub const LENS_STACK_MASK_WIDTH: usize = 1568
pub const LENS_STACK_MASK_HEIGHT: usize = 1572
pub const LENS_STACK_MASK_RADIUS: usize = 1576
pub const LENS_STACK_FRONT_Z: usize = 1580
pub const LENS_STACK_FRONT_APERTURE: usize = 1584
pub const LENS_STACK_FRONT_HEIGHT: usize = 1588
pub const LENS_STACK_FRONT_AREA: usize = 1592
pub const LENS_STACK_SIZE: usize = 1600

pub const LIGHT_BOUNDS_BOUNDS: usize = 0
pub const LIGHT_BOUNDS_SIZE: usize = 52

pub const LIGHT_BVH_DATA_PAIRS: usize = 0
pub const LIGHT_BVH_DATA_PAIRS_RAW: usize = 8
pub const LIGHT_BVH_DATA_N_PAIRS: usize = 16
pub const LIGHT_BVH_DATA_SINGLE_LIGHT_ID: usize = 20
pub const LIGHT_BVH_DATA_SIZE: usize = 24

pub const LIGHT_LE_SAMPLE_RADIANCE: usize = 0
pub const LIGHT_LE_SAMPLE_POINT: usize = 16
pub const LIGHT_LE_SAMPLE_DIRECTION: usize = 28
pub const LIGHT_LE_SAMPLE_NORMAL: usize = 40
pub const LIGHT_LE_SAMPLE_POSITION_PDF: usize = 52
pub const LIGHT_LE_SAMPLE_DIRECTION_PDF: usize = 56
pub const LIGHT_LE_SAMPLE_HAS_NORMAL: usize = 60
pub const LIGHT_LE_SAMPLE_VALID: usize = 64
pub const LIGHT_LE_SAMPLE_POSITION_ERROR: usize = 68
pub const LIGHT_LE_SAMPLE_UV: usize = 80
pub const LIGHT_LE_SAMPLE_SIZE: usize = 96

pub const LIGHT_PATH_CTX_SCENE: usize = 0
pub const LIGHT_PATH_CTX_POWER_SAMPLER: usize = 8
pub const LIGHT_PATH_CTX_CROP_SCALE: usize = 16
pub const LIGHT_PATH_CTX_PROJECTION: usize = 24
pub const LIGHT_PATH_CTX_SIZE: usize = 88

pub const LIGHT_SIBLING_PAIR_CX: usize = 0
pub const LIGHT_SIBLING_PAIR_CY: usize = 8
pub const LIGHT_SIBLING_PAIR_CZ: usize = 16
pub const LIGHT_SIBLING_PAIR_RAD2: usize = 24
pub const LIGHT_SIBLING_PAIR_RADIUS: usize = 32
pub const LIGHT_SIBLING_PAIR_WX: usize = 40
pub const LIGHT_SIBLING_PAIR_WY: usize = 48
pub const LIGHT_SIBLING_PAIR_WZ: usize = 56
pub const LIGHT_SIBLING_PAIR_COS_O: usize = 64
pub const LIGHT_SIBLING_PAIR_SIN_O: usize = 72
pub const LIGHT_SIBLING_PAIR_COS_E: usize = 80
pub const LIGHT_SIBLING_PAIR_PHI: usize = 88
pub const LIGHT_SIBLING_PAIR_TWO_SIDED: usize = 96
pub const LIGHT_SIBLING_PAIR_C0_CHILD: usize = 104
pub const LIGHT_SIBLING_PAIR_C1_CHILD: usize = 108
pub const LIGHT_SIBLING_PAIR_PAD: usize = 112
pub const LIGHT_SIBLING_PAIR_SIZE: usize = 128

pub const LINEAR_BVH_NODE_BOUNDS: usize = 0
pub const LINEAR_BVH_NODE_OFFSET: usize = 24
pub const LINEAR_BVH_NODE_COUNT: usize = 28
pub const LINEAR_BVH_NODE_AXIS: usize = 30
pub const LINEAR_BVH_NODE_SIZE: usize = 32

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
pub const LML_EXR_METADATA_MSE: usize = 80
pub const LML_EXR_METADATA_SIZE: usize = 84

pub const LML_IMAGE_WIDTH: usize = 0
pub const LML_IMAGE_HEIGHT: usize = 4
pub const LML_IMAGE_CHANNELS: usize = 8
pub const LML_IMAGE_FORMAT: usize = 12
pub const LML_IMAGE_ENCODING: usize = 16
pub const LML_IMAGE_COLOR_SPACE: usize = 20
pub const LML_IMAGE_PIXELS: usize = 24
pub const LML_IMAGE_BYTES: usize = 32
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
pub const MAJORANT_ITER_T_MAX: usize = 12
pub const MAJORANT_ITER_SIGMA_T: usize = 16
pub const MAJORANT_ITER_GRID_PTR: usize = 32
pub const MAJORANT_ITER_NEXT_T: usize = 40
pub const MAJORANT_ITER_DELTA_T: usize = 52
pub const MAJORANT_ITER_STEP: usize = 64
pub const MAJORANT_ITER_LIMIT: usize = 76
pub const MAJORANT_ITER_VOXEL: usize = 88
pub const MAJORANT_ITER_SIZE: usize = 112

pub const MATCH_DIR_CTX_DIRECTORY: usize = 0
pub const MATCH_DIR_CTX_LENGTH: usize = 8
pub const MATCH_DIR_CTX_USER_DATA: usize = 16
pub const MATCH_DIR_CTX_OUT_OF_MEMORY: usize = 20
pub const MATCH_DIR_CTX_PREFIX: usize = 24
pub const MATCH_DIR_CTX_ENTRIES: usize = 32
pub const MATCH_DIR_CTX_COUNT: usize = 40
pub const MATCH_DIR_CTX_CAPACITY: usize = 44
pub const MATCH_DIR_CTX_SIZE: usize = 48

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
pub const MBVH8_HIT_STATE_WIN_KIND: usize = 4
pub const MBVH8_HIT_STATE_HIT: usize = 8
pub const MBVH8_HIT_STATE_WIN_MID: usize = 12
pub const MBVH8_HIT_STATE_WIN_TID: usize = 16
pub const MBVH8_HIT_STATE_WIN_B0: usize = 20
pub const MBVH8_HIT_STATE_WIN_B1: usize = 24
pub const MBVH8_HIT_STATE_WIN_B2: usize = 28
pub const MBVH8_HIT_STATE_WIN_CID: usize = 32
pub const MBVH8_HIT_STATE_WIN_S: usize = 36
pub const MBVH8_HIT_STATE_WIN_V: usize = 40
pub const MBVH8_HIT_STATE_WIN_HW: usize = 44
pub const MBVH8_HIT_STATE_WIN_NHIT: usize = 48
pub const MBVH8_HIT_STATE_C_RL: usize = 60
pub const MBVH8_HIT_STATE_CDIR: usize = 68
pub const MBVH8_HIT_STATE_RO: usize = 80
pub const MBVH8_HIT_STATE_RD: usize = 92
pub const MBVH8_HIT_STATE_WINNING: usize = 104
pub const MBVH8_HIT_STATE_LANE: usize = 108
pub const MBVH8_HIT_STATE_SIZE: usize = 112

pub const MBVH8_NODE_ORIGIN: usize = 0
pub const MBVH8_NODE_VALID_MASK_F: usize = 12
pub const MBVH8_NODE_SCALE: usize = 16
pub const MBVH8_NODE_PAD0: usize = 28
pub const MBVH8_NODE_QX: usize = 32
pub const MBVH8_NODE_QY: usize = 48
pub const MBVH8_NODE_QZ: usize = 64
pub const MBVH8_NODE_CHILD_IDX: usize = 80
pub const MBVH8_NODE_CHILD_META: usize = 112
pub const MBVH8_NODE_SIZE: usize = 128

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
pub const MBVH8_STACK_ENTRY_SIZE: usize = 12

pub const MBVH8_STACK_ENTRY_P_INDEX: usize = 0
pub const MBVH8_STACK_ENTRY_P_METADATA: usize = 4
pub const MBVH8_STACK_ENTRY_P_SIZE: usize = 8

pub const MEASURED_BSDF_VALID: usize = 0
pub const MEASURED_BSDF_N_THETA_H: usize = 4
pub const MEASURED_BSDF_N_THETA_D: usize = 8
pub const MEASURED_BSDF_N_PHI_D: usize = 12
pub const MEASURED_BSDF_ALPHA_U: usize = 16
pub const MEASURED_BSDF_ALPHA_V: usize = 20
pub const MEASURED_BSDF_BASE_RGB: usize = 24
pub const MEASURED_BSDF_PATH_COPY: usize = 40
pub const MEASURED_BSDF_RGL: usize = 48
pub const MEASURED_BSDF_SIZE: usize = 56

pub const MEASURED_SS_PRESET_ABSORPTION_R: usize = 8
pub const MEASURED_SS_PRESET_ABSORPTION_G: usize = 12
pub const MEASURED_SS_PRESET_ABSORPTION_B: usize = 16
pub const MEASURED_SS_PRESET_SCATTERING_R: usize = 20
pub const MEASURED_SS_PRESET_SCATTERING_G: usize = 24
pub const MEASURED_SS_PRESET_SCATTERING_B: usize = 28
pub const MEASURED_SS_PRESET_SIZE: usize = 32

pub const MED_BAKED_FLAGS: usize = 8
pub const MED_BAKED_SIGMA_A: usize = 16
pub const MED_BAKED_SIGMA_S: usize = 32
pub const MED_BAKED_LE: usize = 48
pub const MED_BAKED_SIGMA_A_GRID: usize = 64
pub const MED_BAKED_SIGMA_S_GRID: usize = 72
pub const MED_BAKED_LE_GRID: usize = 80
pub const MED_BAKED_NV_PARAMS: usize = 96
pub const MED_BAKED_NV_INVERSE_DIAGONAL: usize = 112
pub const MED_BAKED_NV_COLUMN0: usize = 128
pub const MED_BAKED_NV_COLUMN1: usize = 144
pub const MED_BAKED_NV_COLUMN2: usize = 160
pub const MED_BAKED_NV_TRANSLATION: usize = 176
pub const MED_BAKED_SIZE: usize = 192

pub const MED_RAY_CACHE_MODE: usize = 0
pub const MED_RAY_CACHE_EMISSION_MODE: usize = 4
pub const MED_RAY_CACHE_G: usize = 8
pub const MED_RAY_CACHE_LE_SCALE: usize = 12
pub const MED_RAY_CACHE_SIGMA_A: usize = 16
pub const MED_RAY_CACHE_SIGMA_S: usize = 32
pub const MED_RAY_CACHE_SIGMA_T: usize = 48
pub const MED_RAY_CACHE_LE: usize = 64
pub const MED_RAY_CACHE_DENSITY_ORIGIN: usize = 80
pub const MED_RAY_CACHE_DENSITY_DIRECTION: usize = 92
pub const MED_RAY_CACHE_TEMPERATURE_ORIGIN: usize = 104
pub const MED_RAY_CACHE_TEMPERATURE_DIRECTION: usize = 116
pub const MED_RAY_CACHE_TEMPERATURE_OFFSET: usize = 128
pub const MED_RAY_CACHE_TEMPERATURE_SCALE: usize = 132
pub const MED_RAY_CACHE_SIZE: usize = 144

pub const MIP_CACHE_ENTRY_PATH: usize = 0
pub const MIP_CACHE_ENTRY_WRAP: usize = 8
pub const MIP_CACHE_ENTRY_FMODE: usize = 12
pub const MIP_CACHE_ENTRY_MAX_ANISO: usize = 16
pub const MIP_CACHE_ENTRY_MM: usize = 24
pub const MIP_CACHE_ENTRY_USED: usize = 32
pub const MIP_CACHE_ENTRY_DECODE_OK: usize = 36
pub const MIP_CACHE_ENTRY_IS_LINEAR: usize = 40
pub const MIP_CACHE_ENTRY_GAMMA: usize = 44
pub const MIP_CACHE_ENTRY_SIZE: usize = 48

pub const MLT_BOOTSTRAP_SIZE: usize = 24

pub const MLT_BOOT_CTX_SCENE: usize = 0
pub const MLT_BOOT_CTX_POWER_SAMPLER: usize = 8
pub const MLT_BOOT_CTX_WEIGHTS: usize = 16
pub const MLT_BOOT_CTX_MAX_DEPTH: usize = 24
pub const MLT_BOOT_CTX_SIGMA: usize = 28
pub const MLT_BOOT_CTX_LARGE_STEP_PROBABILITY: usize = 32
pub const MLT_BOOT_CTX_SEED: usize = 36
pub const MLT_BOOT_CTX_HAS_INTERFACE: usize = 40
pub const MLT_BOOT_CTX_CAMERA_DIFFERENTIALS: usize = 48
pub const MLT_BOOT_CTX_SCALE: usize = 56
pub const MLT_BOOT_CTX_FALLBACK: usize = 60
pub const MLT_BOOT_CTX_SIZE: usize = 64

pub const MLT_CHAIN_CTX_SCENE: usize = 0
pub const MLT_CHAIN_CTX_POWER_SAMPLER: usize = 8
pub const MLT_CHAIN_CTX_DISTRIBUTION: usize = 16
pub const MLT_CHAIN_CTX_MAX_DEPTH: usize = 24
pub const MLT_CHAIN_CTX_CHAINS: usize = 32
pub const MLT_CHAIN_CTX_MUTATIONS: usize = 40
pub const MLT_CHAIN_CTX_SIGMA: usize = 48
pub const MLT_CHAIN_CTX_LARGE_STEP_PROBABILITY: usize = 52
pub const MLT_CHAIN_CTX_SEED: usize = 56
pub const MLT_CHAIN_CTX_HAS_INTERFACE: usize = 60
pub const MLT_CHAIN_CTX_CAMERA_DIFFERENTIALS: usize = 64
pub const MLT_CHAIN_CTX_SCALE: usize = 72
pub const MLT_CHAIN_CTX_FALLBACK: usize = 76
pub const MLT_CHAIN_CTX_SIZE: usize = 80

pub const MLT_PRIMARY_SAMPLE_VALUE: usize = 0
pub const MLT_PRIMARY_SAMPLE_LAST_MOD: usize = 8
pub const MLT_PRIMARY_SAMPLE_VALUE_BACKUP: usize = 16
pub const MLT_PRIMARY_SAMPLE_MOD_BACKUP: usize = 24
pub const MLT_PRIMARY_SAMPLE_SIZE: usize = 32

pub const MLT_SAMPLER_RNG: usize = 0
pub const MLT_SAMPLER_SIGMA: usize = 16
pub const MLT_SAMPLER_LARGE_STEP_PROB: usize = 20
pub const MLT_SAMPLER_STREAM_COUNT: usize = 24
pub const MLT_SAMPLER_X_PTR: usize = 32
pub const MLT_SAMPLER_X_LEN: usize = 40
pub const MLT_SAMPLER_X_CAP: usize = 44
pub const MLT_SAMPLER_CURRENT_ITER: usize = 48
pub const MLT_SAMPLER_LARGE_STEP: usize = 56
pub const MLT_SAMPLER_LAST_LARGE_STEP_ITER: usize = 64
pub const MLT_SAMPLER_STREAM_IDX: usize = 72
pub const MLT_SAMPLER_SAMPLE_IDX: usize = 76
pub const MLT_SAMPLER_SIZE: usize = 80

pub const MORTON_PRIM_PRIMITIVE: usize = 0
pub const MORTON_PRIM_MORTON: usize = 4
pub const MORTON_PRIM_OFFSET: usize = 8
pub const MORTON_PRIM_BOUNDS: usize = 12
pub const MORTON_PRIM_CENTROID: usize = 36
pub const MORTON_PRIM_SIZE: usize = 48

pub const NAMED_COORD_SYS_TRANSFORM: usize = 16
pub const NAMED_COORD_SYS_END_TRANSFORM: usize = 144
pub const NAMED_COORD_SYS_SIZE: usize = 272

pub const NORM_CTX_POWER_SPECTRUM: usize = 0
pub const NORM_CTX_DENOMINATOR: usize = 8
pub const NORM_CTX_RESOLUTION: usize = 12
pub const NORM_CTX_SIZE: usize = 16

pub const NVDB_MAJ_JOB_DENSITY: usize = 0
pub const NVDB_MAJ_JOB_GRID: usize = 8
pub const NVDB_MAJ_JOB_X0: usize = 16
pub const NVDB_MAJ_JOB_Y0: usize = 20
pub const NVDB_MAJ_JOB_Z0: usize = 24
pub const NVDB_MAJ_JOB_X1: usize = 28
pub const NVDB_MAJ_JOB_Y1: usize = 32
pub const NVDB_MAJ_JOB_Z1: usize = 36
pub const NVDB_MAJ_JOB_BRICK_X0: usize = 40
pub const NVDB_MAJ_JOB_BRICK_Y0: usize = 44
pub const NVDB_MAJ_JOB_BRICK_Z0: usize = 48
pub const NVDB_MAJ_JOB_BRICK_X1: usize = 52
pub const NVDB_MAJ_JOB_BRICK_Y1: usize = 56
pub const NVDB_MAJ_JOB_BRICK_Z1: usize = 60
pub const NVDB_MAJ_JOB_SIZE: usize = 64

pub const PATH_RENDER_CTX_SCENE: usize = 0
pub const PATH_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 8
pub const PATH_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 12
pub const PATH_RENDER_CTX_SIZE: usize = 64

pub const PBRT_ARENA_SIZE: usize = 32

pub const PBRT_BVH_NODES: usize = 0
pub const PBRT_BVH_N_NODES: usize = 8
pub const PBRT_BVH_PRIMS: usize = 16
pub const PBRT_BVH_N_PRIMS: usize = 24
pub const PBRT_BVH_MESHES: usize = 32
pub const PBRT_BVH_N_MESHES: usize = 40
pub const PBRT_BVH_WORLD_BOUNDS: usize = 44
pub const PBRT_BVH_SHAPES: usize = 72
pub const PBRT_BVH_N_SHAPES: usize = 80
pub const PBRT_BVH_CURVES: usize = 88
pub const PBRT_BVH_N_CURVES: usize = 96
pub const PBRT_BVH_KDTREE: usize = 104
pub const PBRT_BVH_SIZE: usize = 112

pub const PBRT_CAMERA_KIND: usize = 0
pub const PBRT_CAMERA_HAS_SCREEN_WINDOW: usize = 4
pub const PBRT_CAMERA_MOTION: usize = 8
pub const PBRT_CAMERA_RENDER_FROM_CAMERA: usize = 16
pub const PBRT_CAMERA_FOV: usize = 144
pub const PBRT_CAMERA_TAN_HALF_FOV: usize = 148
pub const PBRT_CAMERA_SCREEN_X0: usize = 152
pub const PBRT_CAMERA_SCREEN_X1: usize = 156
pub const PBRT_CAMERA_SCREEN_Y0: usize = 160
pub const PBRT_CAMERA_SCREEN_Y1: usize = 164
pub const PBRT_CAMERA_LENS_RADIUS: usize = 168
pub const PBRT_CAMERA_FOCAL_DISTANCE: usize = 172
pub const PBRT_CAMERA_SHUTTER_OPEN: usize = 176
pub const PBRT_CAMERA_SHUTTER_CLOSE: usize = 180
pub const PBRT_CAMERA_RES_X: usize = 184
pub const PBRT_CAMERA_RES_Y: usize = 188
pub const PBRT_CAMERA_MEDIUM_ID: usize = 192
pub const PBRT_CAMERA_RENDER_ORIGIN: usize = 196
pub const PBRT_CAMERA_SIZE: usize = 208

pub const PBRT_CAM_MIN_DIFF_DX_POSITION: usize = 0
pub const PBRT_CAM_MIN_DIFF_DY_POSITION: usize = 12
pub const PBRT_CAM_MIN_DIFF_DX_DIRECTION: usize = 24
pub const PBRT_CAM_MIN_DIFF_DY_DIRECTION: usize = 36
pub const PBRT_CAM_MIN_DIFF_SIZE: usize = 48

pub const PBRT_CURVE_CP0: usize = 0
pub const PBRT_CURVE_CP1: usize = 12
pub const PBRT_CURVE_CP2: usize = 24
pub const PBRT_CURVE_CP3: usize = 36
pub const PBRT_CURVE_W0: usize = 48
pub const PBRT_CURVE_W1: usize = 52
pub const PBRT_CURVE_U_MIN: usize = 56
pub const PBRT_CURVE_U_MAX: usize = 60
pub const PBRT_CURVE_N0: usize = 64
pub const PBRT_CURVE_N1: usize = 76
pub const PBRT_CURVE_NORM_ANGLE: usize = 88
pub const PBRT_CURVE_INV_SIN_NORM_ANGLE: usize = 92
pub const PBRT_CURVE_CURVE_TYPE: usize = 96
pub const PBRT_CURVE_MAT_ID: usize = 100
pub const PBRT_CURVE_AREA_LIGHT_ID: usize = 104
pub const PBRT_CURVE_REVERSE_ORIENT: usize = 108
pub const PBRT_CURVE_INSIDE_MED_ID: usize = 112
pub const PBRT_CURVE_OUTSIDE_MED_ID: usize = 116
pub const PBRT_CURVE_TRANSFORM: usize = 120
pub const PBRT_CURVE_SIZE: usize = 128

pub const PBRT_CURVE47_W0: usize = 48
pub const PBRT_CURVE47_SIZE: usize = 128

pub const PBRT_EMISSION_TABLE: usize = 8
pub const PBRT_EMISSION_LUMINANCE: usize = 12
pub const PBRT_EMISSION_PEAK: usize = 16
pub const PBRT_EMISSION_VALUES: usize = 20
pub const PBRT_EMISSION_SIZE: usize = 1904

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
pub const PBRT_FILM_MAX_COMPONENT: usize = 28
pub const PBRT_FILM_FLAGS: usize = 32
pub const PBRT_FILM_PIXELS: usize = 40
pub const PBRT_FILM_SPLATS: usize = 48
pub const PBRT_FILM_PIXEL_FILTER: usize = 56
pub const PBRT_FILM_OPTIONS: usize = 80
pub const PBRT_FILM_AUX: usize = 112
pub const PBRT_FILM_SIZE: usize = 120

pub const PBRT_FILTER_KIND: usize = 0
pub const PBRT_FILTER_RADIUS_X: usize = 4
pub const PBRT_FILTER_RADIUS_Y: usize = 8
pub const PBRT_FILTER_PARAM_A: usize = 12
pub const PBRT_FILTER_PARAM_B: usize = 16
pub const PBRT_FILTER_SIZE: usize = 20

pub const PBRT_GFX_STATE_TRANSFORM: usize = 0
pub const PBRT_GFX_STATE_MATERIAL_ID: usize = 128
pub const PBRT_GFX_STATE_HAS_AREA_LIGHT: usize = 132
pub const PBRT_GFX_STATE_AREA_RADIANCE: usize = 136
pub const PBRT_GFX_STATE_AREA_SCALE: usize = 148
pub const PBRT_GFX_STATE_TWO_SIDED: usize = 152
pub const PBRT_GFX_STATE_REVERSE_ORIENTATION: usize = 156
pub const PBRT_GFX_STATE_INSIDE_MEDIUM: usize = 160
pub const PBRT_GFX_STATE_OUTSIDE_MEDIUM: usize = 164
pub const PBRT_GFX_STATE_RGB_SPACE: usize = 168
pub const PBRT_GFX_STATE_LIGHT_SOURCE: usize = 176
pub const PBRT_GFX_STATE_SOURCE_KIND: usize = 184
pub const PBRT_GFX_STATE_ACTIVE_TRANSFORMS: usize = 188
pub const PBRT_GFX_STATE_END_TRANSFORM: usize = 192
pub const PBRT_GFX_STATE_AREA_POWER: usize = 320
pub const PBRT_GFX_STATE_AREA_IMAGE: usize = 328
pub const PBRT_GFX_STATE_SIZE: usize = 336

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
pub const PBRT_INSTANCE_WORLD_FROM_OBJECT: usize = 16
pub const PBRT_INSTANCE_SWAPS_HANDEDNESS: usize = 144
pub const PBRT_INSTANCE_MOTION: usize = 152
pub const PBRT_INSTANCE_SIZE: usize = 160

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
pub const PBRT_LIGHT_RENDER_FROM_LIGHT: usize = 16
pub const PBRT_LIGHT_RGB: usize = 144
pub const PBRT_LIGHT_SCALE: usize = 156
pub const PBRT_LIGHT_POSITION_OR_DIRECTION: usize = 160
pub const PBRT_LIGHT_DIRECTION: usize = 172
pub const PBRT_LIGHT_P0: usize = 184
pub const PBRT_LIGHT_P1: usize = 188
pub const PBRT_LIGHT_MESH_ID: usize = 192
pub const PBRT_LIGHT_FLAGS: usize = 196
pub const PBRT_LIGHT_MEDIUM_ID: usize = 200
pub const PBRT_LIGHT_AUX: usize = 208
pub const PBRT_LIGHT_FULL_DISTRIBUTION: usize = 216
pub const PBRT_LIGHT_COMPENSATED_DISTRIBUTION: usize = 224
pub const PBRT_LIGHT_SCENE_CENTER: usize = 232
pub const PBRT_LIGHT_PHOTOMETRIC_PROXY: usize = 244
pub const PBRT_LIGHT_POLYNOMIAL: usize = 248
pub const PBRT_LIGHT_SPECTRUM_KIND: usize = 264
pub const PBRT_LIGHT_SPECTRUM_TABLE: usize = 272
pub const PBRT_LIGHT_SIZE: usize = 288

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
pub const PBRT_MATERIAL_RGB1: usize = 28
pub const PBRT_MATERIAL_RGB2: usize = 40
pub const PBRT_MATERIAL_ROUGHNESS_U: usize = 52
pub const PBRT_MATERIAL_ROUGHNESS_V: usize = 56
pub const PBRT_MATERIAL_ETA: usize = 60
pub const PBRT_MATERIAL_PARAM0: usize = 64
pub const PBRT_MATERIAL_PARAM1: usize = 68
pub const PBRT_MATERIAL_REMAP_ROUGHNESS: usize = 72
pub const PBRT_MATERIAL_BAKED0: usize = 76
pub const PBRT_MATERIAL_BAKED1: usize = 92
pub const PBRT_MATERIAL_BAKED2: usize = 108
pub const PBRT_MATERIAL_BAKED3: usize = 124
pub const PBRT_MATERIAL_BAKED_FLAGS: usize = 140
pub const PBRT_MATERIAL_RGB_SPACES: usize = 144
pub const PBRT_MATERIAL_SEED: usize = 168
pub const PBRT_MATERIAL_SAMPLE_COUNT: usize = 172
pub const PBRT_MATERIAL_MAX_DEPTH: usize = 176
pub const PBRT_MATERIAL_TEXTURE3: usize = 180
pub const PBRT_MATERIAL_TEXTURE4: usize = 184
pub const PBRT_MATERIAL_LAYER_PARAMS: usize = 188
pub const PBRT_MATERIAL_LAYER_FLAGS: usize = 212
// PbrtSpectrumCurve starts with a next pointer and stores interleaved pairs inline.
pub const PBRT_CURVE_CHANNEL: usize = 8
pub const PBRT_CURVE_COUNT: usize = 12
pub const PBRT_CURVE_PAIRS: usize = 16
pub const PBRT_MATERIAL_SPECTRA: usize = 216
pub const PBRT_MATERIAL_SIZE: usize = 224

pub const PBRT_MEDIUM_KIND: usize = 0
pub const PBRT_MEDIUM_RENDER_FROM_MEDIUM: usize = 16
pub const PBRT_MEDIUM_BOUNDS: usize = 144
pub const PBRT_MEDIUM_SIGMA_A_RGB: usize = 168
pub const PBRT_MEDIUM_SIGMA_S_RGB: usize = 180
pub const PBRT_MEDIUM_LE_RGB: usize = 192
pub const PBRT_MEDIUM_SIGMA_SCALE: usize = 204
pub const PBRT_MEDIUM_LE_SCALE: usize = 208
pub const PBRT_MEDIUM_G: usize = 212
pub const PBRT_MEDIUM_TEMPERATURE_OFFSET: usize = 216
pub const PBRT_MEDIUM_TEMPERATURE_SCALE: usize = 220
pub const PBRT_MEDIUM_NX: usize = 224
pub const PBRT_MEDIUM_NY: usize = 228
pub const PBRT_MEDIUM_NZ: usize = 232
pub const PBRT_MEDIUM_DENSITY: usize = 240
pub const PBRT_MEDIUM_TEMPERATURE: usize = 248
pub const PBRT_MEDIUM_EMISSION_SCALE: usize = 256
pub const PBRT_MEDIUM_SIGMA_A_GRID: usize = 264
pub const PBRT_MEDIUM_SIGMA_S_GRID: usize = 272
pub const PBRT_MEDIUM_LE_GRID: usize = 280
pub const PBRT_MEDIUM_MAJORANT_GRID: usize = 288
pub const PBRT_MEDIUM_IS_EMISSIVE: usize = 296
pub const PBRT_MEDIUM_CLOUD_DENSITY: usize = 300
pub const PBRT_MEDIUM_CLOUD_WISPINESS: usize = 304
pub const PBRT_MEDIUM_CLOUD_FREQUENCY: usize = 308
pub const PBRT_MEDIUM_RGB_SPACES: usize = 312
pub const PBRT_MEDIUM_SIGMA_A_TABLE: usize = 336
pub const PBRT_MEDIUM_SIGMA_S_TABLE: usize = 344
pub const PBRT_MEDIUM_SIZE: usize = 352

pub const PBRT_MEDIUM47_KIND: usize = 0
pub const PBRT_MEDIUM47_RENDER_FROM_MEDIUM: usize = 16
pub const PBRT_MEDIUM47_BOUNDS: usize = 144
pub const PBRT_MEDIUM47_LE_RGB: usize = 192
pub const PBRT_MEDIUM47_SIGMA_SCALE: usize = 204
pub const PBRT_MEDIUM47_LE_SCALE: usize = 208
pub const PBRT_MEDIUM47_DENSITY: usize = 240
pub const PBRT_MEDIUM47_MAJORANT_GRID: usize = 288
pub const PBRT_MEDIUM47_IS_EMISSIVE: usize = 296
pub const PBRT_MEDIUM47_SIZE: usize = 352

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
pub const PBRT_NANO_VDB_GRID_INVERSE_MATRIX: usize = 40
pub const PBRT_NANO_VDB_GRID_TRANSLATION: usize = 76
pub const PBRT_NANO_VDB_GRID_SIZE: usize = 112

pub const PBRT_NANO_VDB_GRID36_SIZE: usize = 112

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
pub const PBRT_PARSE_CTX_GRAPHICS_STACK: usize = 16
pub const PBRT_PARSE_CTX_GRAPHICS_DEPTH: usize = 21520
pub const PBRT_PARSE_CTX_TRANSFORM_STACK: usize = 21536
pub const PBRT_PARSE_CTX_TRANSFORM_DEPTH: usize = 29728
pub const PBRT_PARSE_CTX_NAMED_TEXTURES: usize = 29736
pub const PBRT_PARSE_CTX_N_TEXTURES: usize = 29744
pub const PBRT_PARSE_CTX_CAP_TEXTURES: usize = 29748
pub const PBRT_PARSE_CTX_NAMED_MATERIALS: usize = 29752
pub const PBRT_PARSE_CTX_N_MATERIALS: usize = 29760
pub const PBRT_PARSE_CTX_CAP_MATERIALS: usize = 29764
pub const PBRT_PARSE_CTX_NAMED_MEDIA: usize = 29768
pub const PBRT_PARSE_CTX_N_MEDIA: usize = 29776
pub const PBRT_PARSE_CTX_CAP_MEDIA: usize = 29780
pub const PBRT_PARSE_CTX_IN_WORLD: usize = 29784
pub const PBRT_PARSE_CTX_CAMERA_KIND: usize = 29788
pub const PBRT_PARSE_CTX_WORLD_FROM_CAMERA: usize = 29792
pub const PBRT_PARSE_CTX_CAMERA_FOV: usize = 29920
pub const PBRT_PARSE_CTX_LENS_RADIUS: usize = 29924
pub const PBRT_PARSE_CTX_FOCAL_DISTANCE: usize = 29928
pub const PBRT_PARSE_CTX_SHUTTER_OPEN: usize = 29932
pub const PBRT_PARSE_CTX_SHUTTER_CLOSE: usize = 29936
pub const PBRT_PARSE_CTX_CAMERA_MEDIUM: usize = 29940
pub const PBRT_PARSE_CTX_HAS_SCREEN_WINDOW: usize = 29944
pub const PBRT_PARSE_CTX_SCREEN_X0: usize = 29948
pub const PBRT_PARSE_CTX_SCREEN_X1: usize = 29952
pub const PBRT_PARSE_CTX_SCREEN_Y0: usize = 29956
pub const PBRT_PARSE_CTX_SCREEN_Y1: usize = 29960
pub const PBRT_PARSE_CTX_FILM_WIDTH: usize = 29964
pub const PBRT_PARSE_CTX_FILM_HEIGHT: usize = 29968
pub const PBRT_PARSE_CTX_HAS_CROP: usize = 29972
pub const PBRT_PARSE_CTX_CROP_X0: usize = 29976
pub const PBRT_PARSE_CTX_CROP_X1: usize = 29980
pub const PBRT_PARSE_CTX_CROP_Y0: usize = 29984
pub const PBRT_PARSE_CTX_CROP_Y1: usize = 29988
pub const PBRT_PARSE_CTX_HAS_PIXEL_BOUNDS: usize = 29992
pub const PBRT_PARSE_CTX_PIXEL_X0: usize = 29996
pub const PBRT_PARSE_CTX_PIXEL_X1: usize = 30000
pub const PBRT_PARSE_CTX_PIXEL_Y0: usize = 30004
pub const PBRT_PARSE_CTX_PIXEL_Y1: usize = 30008
pub const PBRT_PARSE_CTX_MAX_COMPONENT: usize = 30012
pub const PBRT_PARSE_CTX_FILM_FILTER: usize = 30016
pub const PBRT_PARSE_CTX_FILM_FLAGS: usize = 30036
pub const PBRT_PARSE_CTX_MLT_MUTATIONS_PER_PIXEL: usize = 30040
pub const PBRT_PARSE_CTX_INCLUDE_PATHS: usize = 30048
pub const PBRT_PARSE_CTX_IN_OBJECT_DEF: usize = 30560
pub const PBRT_PARSE_CTX_FILM_ISO: usize = 30564
pub const PBRT_PARSE_CTX_MIP_CACHE: usize = 30568
pub const PBRT_PARSE_CTX_N_MIP_MAPS: usize = 30576
pub const PBRT_PARSE_CTX_CAP_MIP_MAPS: usize = 30580
pub const PBRT_PARSE_CTX_CURRENT_PROTO: usize = 30584
pub const PBRT_PARSE_CTX_PLY_QUEUE: usize = 30592
pub const PBRT_PARSE_CTX_N_PLY: usize = 30600
pub const PBRT_PARSE_CTX_CAP_PLY: usize = 30604
pub const PBRT_PARSE_CTX_PARAM_ARENA: usize = 30608
pub const PBRT_PARSE_CTX_WHITE_BALANCE: usize = 30648
pub const PBRT_PARSE_CTX_DISPLACEMENT_QUEUE: usize = 30656
pub const PBRT_PARSE_CTX_N_DISPLACEMENTS: usize = 30664
pub const PBRT_PARSE_CTX_CAP_DISPLACEMENTS: usize = 30668
pub const PBRT_PARSE_CTX_MIP_HASH: usize = 30672
pub const PBRT_PARSE_CTX_MIP_HASH_CAPACITY: usize = 30680
pub const PBRT_PARSE_CTX_SENSOR_ID: usize = 30684
pub const PBRT_PARSE_CTX_COORDINATE_SYSTEMS: usize = 30688
pub const PBRT_PARSE_CTX_N_SYSTEMS: usize = 30696
pub const PBRT_PARSE_CTX_CAP_SYSTEMS: usize = 30700
pub const PBRT_PARSE_CTX_FILM_OPTIONS: usize = 30704
pub const PBRT_PARSE_CTX_DEFAULT_SEED: usize = 30736
pub const PBRT_PARSE_CTX_RENDER_ORIGIN: usize = 30740
pub const PBRT_PARSE_CTX_FILM_DIAGONAL: usize = 30752
pub const PBRT_PARSE_CTX_RENDER_SPACE: usize = 30756
pub const PBRT_PARSE_CTX_HAS_SAMPLER_SEED: usize = 30760
pub const PBRT_PARSE_CTX_HAS_SPPM_SEED: usize = 30761
pub const PBRT_PARSE_CTX_WORLD_FROM_RENDER: usize = 30768
pub const PBRT_PARSE_CTX_TRANSFORM_END_STACK: usize = 30896
pub const PBRT_PARSE_CTX_ACTIVE_TRANSFORMS: usize = 39088
pub const PBRT_PARSE_CTX_TRANSFORM_START_TIME: usize = 39344
pub const PBRT_PARSE_CTX_TRANSFORM_END_TIME: usize = 39348
pub const PBRT_PARSE_CTX_DISPLACEMENT_EDGE_SCALE: usize = 39352
pub const PBRT_PARSE_CTX_CAMERA_MOTION: usize = 39360
pub const PBRT_PARSE_CTX_CAMERA_LENS_PATH: usize = 39368
pub const PBRT_PARSE_CTX_CAMERA_ERROR: usize = 39376
pub const PBRT_PARSE_CTX_APERTURE_DIAMETER: usize = 39384
pub const PBRT_PARSE_CTX_FOCUS_DISTANCE: usize = 39388
pub const PBRT_PARSE_CTX_INTEGRATOR_LOCATION: usize = 39392
pub const PBRT_PARSE_CTX_CAMERA_APERTURE_PATH: usize = 39400
pub const PBRT_PARSE_CTX_CAMERA_LOCATION: usize = 39408
pub const PBRT_PARSE_CTX_SIZE: usize = 39424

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
pub const PBRT_PREPARED_BSDF_F1: usize = 12
pub const PBRT_PREPARED_BSDF_FRAME: usize = 16
pub const PBRT_PREPARED_BSDF_WO_LOCAL: usize = 52
pub const PBRT_PREPARED_BSDF_DISTRIBUTION0: usize = 64
pub const PBRT_PREPARED_BSDF_DISTRIBUTION1: usize = 72
pub const PBRT_PREPARED_BSDF_SPEC0: usize = 80
pub const PBRT_PREPARED_BSDF_SPEC1: usize = 96
pub const PBRT_PREPARED_BSDF_SPEC2: usize = 112
pub const PBRT_PREPARED_BSDF_MATERIAL: usize = 128
pub const PBRT_PREPARED_BSDF_COATING_G: usize = 136
pub const PBRT_PREPARED_BSDF_WO_PDF: usize = 140
pub const PBRT_PREPARED_BSDF_SIZE: usize = 160

pub const PBRT_PROC_TEX_DATA_TEX_A: usize = 0
pub const PBRT_PROC_TEX_DATA_TEX_B: usize = 4
pub const PBRT_PROC_TEX_DATA_TEX_C: usize = 8
pub const PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM: usize = 12
pub const PBRT_PROC_TEX_DATA_C0: usize = 16
pub const PBRT_PROC_TEX_DATA_C1: usize = 28
pub const PBRT_PROC_TEX_DATA_V10: usize = 40
pub const PBRT_PROC_TEX_DATA_V11: usize = 52
pub const PBRT_PROC_TEX_DATA_P0: usize = 64
pub const PBRT_PROC_TEX_DATA_P1: usize = 68
pub const PBRT_PROC_TEX_DATA_P2: usize = 72
pub const PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER: usize = 80
pub const PBRT_PROC_TEX_DATA_SIZE: usize = 176

pub const PBRT_PROC_TEX_DATA47_C0: usize = 16
pub const PBRT_PROC_TEX_DATA47_C1: usize = 28
pub const PBRT_PROC_TEX_DATA47_V10: usize = 40
pub const PBRT_PROC_TEX_DATA47_V11: usize = 52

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
pub const PBRT_PROTO_LAST_TEXTURES: usize = 168
pub const PBRT_PROTO_IS_BUILT: usize = 176
pub const PBRT_PROTO_CHILDREN: usize = 184
pub const PBRT_PROTO_N_CHILDREN: usize = 192
pub const PBRT_PROTO_CAP_CHILDREN: usize = 196
pub const PBRT_PROTO_SIZE: usize = 200

pub const PBRT_PTEX_SIZE: usize = 112

pub const PBRT_RAY_DIFF_RY_ORIGIN: usize = 12
pub const PBRT_RAY_DIFF_RX_DIRECTION: usize = 24
pub const PBRT_RAY_DIFF_RY_DIRECTION: usize = 36
pub const PBRT_RAY_DIFF_SIZE: usize = 48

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
pub const PBRT_SAMPLER_ZSOBOL_KEY: usize = 96
pub const PBRT_SAMPLER_ZSOBOL_VALID: usize = 104
pub const PBRT_SAMPLER_ZSOBOL_PREFIX: usize = 112
pub const PBRT_SAMPLER_SIZE: usize = 624

pub const PBRT_SCENE_CAMERA: usize = 0
pub const PBRT_SCENE_FILM: usize = 208
pub const PBRT_SCENE_SAMPLER_KIND: usize = 328
pub const PBRT_SCENE_SPP: usize = 332
pub const PBRT_SCENE_INTEGRATOR_KIND: usize = 336
pub const PBRT_SCENE_MAX_DEPTH: usize = 340
pub const PBRT_SCENE_LIGHT_SAMPLER_KIND: usize = 344
pub const PBRT_SCENE_OUTPUT_FILENAME: usize = 352
pub const PBRT_SCENE_BASE_DIR: usize = 360
pub const PBRT_SCENE_MESHES: usize = 368
pub const PBRT_SCENE_N_MESHES: usize = 376
pub const PBRT_SCENE_CAP_MESHES: usize = 380
pub const PBRT_SCENE_TEXTURES: usize = 384
pub const PBRT_SCENE_N_TEXTURES: usize = 392
pub const PBRT_SCENE_CAP_TEXTURES: usize = 396
pub const PBRT_SCENE_MATERIALS: usize = 400
pub const PBRT_SCENE_N_MATERIALS: usize = 408
pub const PBRT_SCENE_CAP_MATERIALS: usize = 412
pub const PBRT_SCENE_LIGHTS: usize = 416
pub const PBRT_SCENE_N_LIGHTS: usize = 424
pub const PBRT_SCENE_CAP_LIGHTS: usize = 428
pub const PBRT_SCENE_BVH: usize = 432
pub const PBRT_SCENE_LIGHT_SAMPLER: usize = 544
pub const PBRT_SCENE_MEDIA: usize = 648
pub const PBRT_SCENE_N_MEDIA: usize = 656
pub const PBRT_SCENE_CAP_MEDIA: usize = 660
pub const PBRT_SCENE_CURVES: usize = 664
pub const PBRT_SCENE_N_CURVES: usize = 672
pub const PBRT_SCENE_N_CURVE_PARENTS: usize = 676
pub const PBRT_SCENE_SHAPES: usize = 680
pub const PBRT_SCENE_N_SHAPES: usize = 688
pub const PBRT_SCENE_CAP_SHAPES: usize = 692
pub const PBRT_SCENE_SEED: usize = 696
pub const PBRT_SCENE_USE_WAVEFRONT: usize = 700
pub const PBRT_SCENE_EXTRA_INT: usize = 704
pub const PBRT_SCENE_EXTRA_FLOAT: usize = 708
pub const PBRT_SCENE_IMAGES: usize = 712
pub const PBRT_SCENE_N_IMAGES: usize = 720
pub const PBRT_SCENE_CAP_IMAGES: usize = 724
pub const PBRT_SCENE_INFINITE_LIGHT_IDS: usize = 728
pub const PBRT_SCENE_N_INFINITE_LIGHTS: usize = 736
pub const PBRT_SCENE_ACCEL_KIND: usize = 740
pub const PBRT_SCENE_ACCEL_AUX: usize = 744
pub const PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED: usize = 752
pub const PBRT_SCENE_LARGE_STEP_PROBABILITY: usize = 756
pub const PBRT_SCENE_RANDOMIZATION: usize = 760
pub const PBRT_SCENE_GRID_WIDTH: usize = 764
pub const PBRT_SCENE_DISABLE_STRATIFIED_JITTER: usize = 768
pub const PBRT_SCENE_DISABLED_JITTER_MASK: usize = 772
pub const PBRT_SCENE_REGULARIZE: usize = 776
pub const PBRT_SCENE_OPTIONS_SEED: usize = 780
pub const PBRT_SCENE_INTEGRATOR_NAME: usize = 784
pub const PBRT_SCENE_FUNCTION_NAME: usize = 792
pub const PBRT_SCENE_FUNCTION_OUTPUT: usize = 800
pub const PBRT_SCENE_FUNCTION_IMAGE: usize = 808
pub const PBRT_SCENE_SIZE: usize = 816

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
pub const PBRT_SHAPE_RENDER_FROM_OBJECT: usize = 16
pub const PBRT_SHAPE_P0: usize = 144
pub const PBRT_SHAPE_P1: usize = 148
pub const PBRT_SHAPE_P2: usize = 152
pub const PBRT_SHAPE_P3: usize = 156
pub const PBRT_SHAPE_P4: usize = 160
pub const PBRT_SHAPE_P5: usize = 164
pub const PBRT_SHAPE_EXTRA: usize = 168
pub const PBRT_SHAPE_MAT_ID: usize = 176
pub const PBRT_SHAPE_AREA_LIGHT_ID: usize = 180
pub const PBRT_SHAPE_REVERSE_ORIENT: usize = 184
pub const PBRT_SHAPE_SWAPS_HANDEDNESS: usize = 188
pub const PBRT_SHAPE_INSIDE_MED_ID: usize = 192
pub const PBRT_SHAPE_OUTSIDE_MED_ID: usize = 196
pub const PBRT_SHAPE_SIZE: usize = 208

pub const PBRT_STAT_SLOT_NAME: usize = 0
pub const PBRT_STAT_SLOT_KIND: usize = 8
pub const PBRT_STAT_SLOT_VALUE: usize = 16
pub const PBRT_STAT_SLOT_DENOMINATOR: usize = 24
pub const PBRT_STAT_SLOT_SIZE: usize = 32

pub const PBRT_TEXTURE_KIND: usize = 0
pub const PBRT_TEXTURE_FLAGS: usize = 4
pub const PBRT_TEXTURE_VALUE: usize = 8
pub const PBRT_TEXTURE_U_SCALE: usize = 20
pub const PBRT_TEXTURE_V_SCALE: usize = 24
pub const PBRT_TEXTURE_U_OFFSET: usize = 28
pub const PBRT_TEXTURE_V_OFFSET: usize = 32
pub const PBRT_TEXTURE_MIP_MAP: usize = 40
pub const PBRT_TEXTURE_EXTRA: usize = 48
pub const PBRT_TEXTURE_RGB_SPACE: usize = 56
pub const PBRT_TEXTURE_SIZE: usize = 64

pub const PBRT_TEXTURE47_EXTRA: usize = 48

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

pub const PIECEWISE_CONSTANT1D_SIZE: usize = 32

pub const PIECEWISE_CONSTANT2D_NU: usize = 0
pub const PIECEWISE_CONSTANT2D_NV: usize = 4
pub const PIECEWISE_CONSTANT2D_INV_NU: usize = 8
pub const PIECEWISE_CONSTANT2D_INV_NV: usize = 12
pub const PIECEWISE_CONSTANT2D_MARG_PTR: usize = 16
pub const PIECEWISE_CONSTANT2D_COND_PTR: usize = 24
pub const PIECEWISE_CONSTANT2D_WEIGHTS: usize = 32
pub const PIECEWISE_CONSTANT2D_INTEGRAL: usize = 40
pub const PIECEWISE_CONSTANT2D_FLAGS: usize = 44
pub const PIECEWISE_CONSTANT2D_MARG_GUIDE: usize = 48
pub const PIECEWISE_CONSTANT2D_COND_GUIDE: usize = 56
pub const PIECEWISE_CONSTANT2D_PACKED_PIX: usize = 64
pub const PIECEWISE_CONSTANT2D_ROW_INTEGRALS: usize = 72
pub const PIECEWISE_CONSTANT2D_SIZE: usize = 80

pub const PL2D_WIDTH: usize = 0
pub const PL2D_HEIGHT: usize = 4
pub const PL2D_PATCH_X: usize = 8
pub const PL2D_PATCH_Y: usize = 12
pub const PL2D_INVERSE_PATCH_X: usize = 16
pub const PL2D_INVERSE_PATCH_Y: usize = 20
pub const PL2D_EVAL_SCALE: usize = 24
pub const PL2D_SLICE_SIZE: usize = 28
pub const PL2D_PARAMETER0_SIZE: usize = 32
pub const PL2D_PARAMETER1_SIZE: usize = 36
pub const PL2D_PARAMETER2_SIZE: usize = 40
pub const PL2D_STRIDE0: usize = 44
pub const PL2D_STRIDE1: usize = 48
pub const PL2D_STRIDE2: usize = 52
pub const PL2D_PARAMETERS0: usize = 56
pub const PL2D_PARAMETERS1: usize = 64
pub const PL2D_PARAMETERS2: usize = 72
pub const PL2D_VALUES: usize = 80
pub const PL2D_MARGINAL_CDF: usize = 88
pub const PL2D_CONDITIONAL_CDF: usize = 96
pub const PL2D_RESERVED0: usize = 104
pub const PL2D_RESERVED1: usize = 108
pub const PL2D_RESERVED2: usize = 112

pub const PLY_JOB_CTX_SCENE: usize = 0
pub const PLY_JOB_CTX_ENTRIES: usize = 8
pub const PLY_JOB_CTX_SIZE: usize = 16

pub const PORTAL_SIZE: usize = 56

pub const POWER_ALIAS_SUM: usize = 24

pub const PROTO_JOB_CTX_ENTRIES: usize = 0
pub const PROTO_JOB_CTX_TEXTURES: usize = 8
pub const PROTO_JOB_CTX_SIZE: usize = 16

pub const RGB_COLOR_SPACE_RED: usize = 0
pub const RGB_COLOR_SPACE_GREEN: usize = 8
pub const RGB_COLOR_SPACE_BLUE: usize = 16
pub const RGB_COLOR_SPACE_WHITE: usize = 24
pub const RGB_COLOR_SPACE_XYZ_FROM_RGB: usize = 32
pub const RGB_COLOR_SPACE_RGB_FROM_XYZ: usize = 68
pub const RGB_COLOR_SPACE_ILLUMINANT: usize = 104
pub const RGB_COLOR_SPACE_SPECTRUM_TABLE: usize = 112
pub const RGB_COLOR_SPACE_SIZE: usize = 120

pub const RGL_BSDF_DATA_ISOTROPIC: usize = 0
pub const RGL_BSDF_DATA_N_PHI: usize = 4
pub const RGL_BSDF_DATA_N_THETA: usize = 8
pub const RGL_BSDF_DATA_N_WAVELENGTHS: usize = 12
pub const RGL_BSDF_DATA_PHI: usize = 16
pub const RGL_BSDF_DATA_THETA: usize = 24
pub const RGL_BSDF_DATA_WAVELENGTHS: usize = 32
pub const RGL_BSDF_DATA_NDF: usize = 40
pub const RGL_BSDF_DATA_SIGMA: usize = 160
pub const RGL_BSDF_DATA_VNDF: usize = 280
pub const RGL_BSDF_DATA_LUMINANCE: usize = 400
pub const RGL_BSDF_DATA_SPECTRA: usize = 520
pub const RGL_BSDF_DATA_RESERVED0: usize = 640
pub const RGL_BSDF_DATA_RESERVED1: usize = 644
pub const RGL_BSDF_DATA_RESERVED2: usize = 648
pub const RGL_BSDF_DATA_RESERVED3: usize = 652
pub const RGL_BSDF_DATA_RESERVED4: usize = 656
pub const RGL_BSDF_DATA_RESERVED5: usize = 660
pub const RGL_BSDF_DATA_SIZE: usize = 664

pub const SAMPLED_WAVELENGTHS_LAMBDA: usize = 0
pub const SAMPLED_WAVELENGTHS_DENSITY: usize = 16
pub const SAMPLED_WAVELENGTHS_SIZE: usize = 32

pub const SIMPLE_RENDER_CTX_SCENE: usize = 0
pub const SIMPLE_RENDER_CTX_SCALE: usize = 8
pub const SIMPLE_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 12
pub const SIMPLE_RENDER_CTX_SIZE: usize = 64

pub const SKY_CTX_IMAGE: usize = 0
pub const SKY_CTX_MODEL: usize = 8
pub const SKY_CTX_WAVELENGTHS: usize = 16
pub const SKY_CTX_WEIGHT_X: usize = 24
pub const SKY_CTX_WEIGHT_Y: usize = 32
pub const SKY_CTX_WEIGHT_Z: usize = 40
pub const SKY_CTX_SUN_DIRECTION: usize = 48
pub const SKY_CTX_RESOLUTION: usize = 60
pub const SKY_CTX_SIZE: usize = 64

pub const SPPM_BATCH_LOGS: usize = 8
pub const SPPM_BATCH_FIRST: usize = 16
pub const SPPM_BATCH_SIZE: usize = 24

pub const SPPM_BLOCK_HITS: usize = 4
pub const SPPM_BLOCK_SIZE: usize = 65540

pub const SPPM_BOUNDS_RED_BOUNDS: usize = 0
pub const SPPM_BOUNDS_RED_MAXIMUM_RADIUS: usize = 24
pub const SPPM_BOUNDS_RED_ANY_HIT: usize = 28
pub const SPPM_BOUNDS_RED_SIZE: usize = 64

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
pub const SPPM_CTX_GRID_BOUNDS: usize = 84
pub const SPPM_CTX_GRID_RES: usize = 108
pub const SPPM_CTX_PASS_SWL: usize = 128
pub const SPPM_CTX_SEED: usize = 160
pub const SPPM_CTX_ACCS: usize = 168
pub const SPPM_CTX_B_RED: usize = 176
pub const SPPM_CTX_NPIX: usize = 184
pub const SPPM_CTX_B_CHUNKS: usize = 192
pub const SPPM_CTX_RGB_MAT: usize = 208
pub const SPPM_CTX_X1: usize = 256
pub const SPPM_CTX_FULL_W: usize = 260
pub const SPPM_CTX_FULL_H: usize = 264
pub const SPPM_CTX_FILM_PIX: usize = 272
pub const SPPM_CTX_RHO: usize = 280
pub const SPPM_CTX_VP_DIFFS: usize = 304
pub const SPPM_CTX_PROJECTION: usize = 312
pub const SPPM_CTX_SIZE: usize = 384
pub const TEXTURE_DIFFS_SIZE: usize = 52

pub const SPPM_DEPOSIT_SIZE: usize = 16

pub const SPPM_GRID_NODE_NEXT: usize = 0
pub const SPPM_GRID_NODE_PIDX: usize = 8
pub const SPPM_GRID_NODE_X: usize = 12
pub const SPPM_GRID_NODE_Y: usize = 16
pub const SPPM_GRID_NODE_Z: usize = 20
pub const SPPM_GRID_NODE_SIZE: usize = 24

pub const SPPM_PHOTON_ACC_RADIANCE: usize = 0
pub const SPPM_PHOTON_ACC_COUNT: usize = 16
pub const SPPM_PHOTON_ACC_SIZE: usize = 24

pub const SPPM_PIXEL_RADIUS: usize = 0
pub const SPPM_PIXEL_LD: usize = 4
pub const SPPM_PIXEL_TAU: usize = 16
pub const SPPM_PIXEL_N: usize = 28
pub const SPPM_PIXEL_VP_VALID: usize = 32
pub const SPPM_PIXEL_VP_P: usize = 36
pub const SPPM_PIXEL_VP_WO: usize = 48
pub const SPPM_PIXEL_VP_NS: usize = 60
pub const SPPM_PIXEL_VP_DPDU: usize = 72
pub const SPPM_PIXEL_VP_UV: usize = 84
pub const SPPM_PIXEL_VP_MAT_ID: usize = 92
pub const SPPM_PIXEL_VP_BETA: usize = 96
pub const SPPM_PIXEL_VP_TRI_IDX: usize = 112
pub const SPPM_PIXEL_VP_HERO: usize = 116
pub const SPPM_PIXEL_SIZE: usize = 128

pub const SQUARE_MATRIX3_ELEMENTS: usize = 0
pub const SQUARE_MATRIX3_SIZE: usize = 36

pub const SQUARE_MATRIX4_ROWS: usize = 0
pub const SQUARE_MATRIX4_SIZE: usize = 64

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
pub const SURFACE_INTERACTION_ERROR: usize = 12
pub const SURFACE_INTERACTION_WO: usize = 24
pub const SURFACE_INTERACTION_NORMAL: usize = 36
pub const SURFACE_INTERACTION_SHADING_NORMAL: usize = 48
pub const SURFACE_INTERACTION_DPDU: usize = 60
pub const SURFACE_INTERACTION_DPDV: usize = 72
pub const SURFACE_INTERACTION_UV: usize = 84
pub const SURFACE_INTERACTION_T: usize = 92
pub const SURFACE_INTERACTION_MATERIAL: usize = 96
pub const SURFACE_INTERACTION_LIGHT: usize = 100
pub const SURFACE_INTERACTION_MESH: usize = 104
pub const SURFACE_INTERACTION_FACE: usize = 108
pub const SURFACE_INTERACTION_INSIDE: usize = 112
pub const SURFACE_INTERACTION_OUTSIDE: usize = 116
pub const SURFACE_INTERACTION_DNDU: usize = 120
pub const SURFACE_INTERACTION_DNDV: usize = 132
pub const SURFACE_INTERACTION_SHADING_DPDU: usize = 144
pub const SURFACE_INTERACTION_SHADING_DPDV: usize = 156
pub const SURFACE_INTERACTION_SIZE: usize = 168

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
pub const TOP_BOUNDS_OUT_BOUNDS_MAX: usize = 16
pub const TOP_BOUNDS_OUT_CENTROID_MIN: usize = 32
pub const TOP_BOUNDS_OUT_CENTROID_MAX: usize = 48
pub const TOP_BOUNDS_OUT_SIZE: usize = 64

pub const TOP_BUCKET_CTX_PRIMS: usize = 0
pub const TOP_BUCKET_CTX_START: usize = 8
pub const TOP_BUCKET_CTX_END: usize = 12
pub const TOP_BUCKET_CTX_N_SLICES: usize = 16
pub const TOP_BUCKET_CTX_DIMENSION: usize = 20
pub const TOP_BUCKET_CTX_CENTROID_MIN: usize = 24
pub const TOP_BUCKET_CTX_INVERSE_EXTENT: usize = 28
pub const TOP_BUCKET_CTX_OUTPUTS: usize = 32
pub const TOP_BUCKET_CTX_SIZE: usize = 40

pub const TOP_BUCKET_SLICE_BOUNDS_MIN: usize = 0
pub const TOP_BUCKET_SLICE_BOUNDS_MAX: usize = 192
pub const TOP_BUCKET_SLICE_COUNT: usize = 384
pub const TOP_BUCKET_SLICE_SIZE: usize = 448

pub const TOP_HOARE_CTX_BPRIMS: usize = 0
pub const TOP_HOARE_CTX_CHUNK_START: usize = 8
pub const TOP_HOARE_CTX_LEFT_CNT: usize = 16
pub const TOP_HOARE_CTX_DIM: usize = 24
pub const TOP_HOARE_CTX_SPLIT_THRESH2: usize = 28
pub const TOP_HOARE_CTX_P_OUTS: usize = 32
pub const TOP_HOARE_CTX_SIZE: usize = 40

pub const TOP_MED_CTX_BPRIMS: usize = 0
pub const TOP_MED_CTX_TOP_NODES: usize = 8
pub const TOP_MED_CTX_MED_IDS: usize = 16
pub const TOP_MED_CTX_MED_OK: usize = 24
pub const TOP_MED_CTX_BASE_ID: usize = 32
pub const TOP_MED_CTX_SIZE: usize = 40

pub const TOP_NODE_BMIN: usize = 0
pub const TOP_NODE_BMAX: usize = 16
pub const TOP_NODE_C2MIN: usize = 32
pub const TOP_NODE_C2MAX: usize = 48
pub const TOP_NODE_LEFT: usize = 64
pub const TOP_NODE_RIGHT: usize = 68
pub const TOP_NODE_AXIS: usize = 72
pub const TOP_NODE_START: usize = 76
pub const TOP_NODE_END: usize = 80
pub const TOP_NODE_DEPTH: usize = 84
pub const TOP_NODE_DST_OFF: usize = 88
pub const TOP_NODE_IN_SCRATCH: usize = 92
pub const TOP_NODE_SIZE: usize = 96

pub const TOP_PART_OUT_LBMN: usize = 0
pub const TOP_PART_OUT_LBMX: usize = 16
pub const TOP_PART_OUT_LC2MN: usize = 32
pub const TOP_PART_OUT_LC2MX: usize = 48
pub const TOP_PART_OUT_RBMN: usize = 64
pub const TOP_PART_OUT_RBMX: usize = 80
pub const TOP_PART_OUT_RC2MN: usize = 96
pub const TOP_PART_OUT_RC2MX: usize = 112
pub const TOP_PART_OUT_SIZE: usize = 128

pub const TOP_SWAP_CTX_PRIMS: usize = 0
pub const TOP_SWAP_CTX_JOBS: usize = 8
pub const TOP_SWAP_CTX_SIZE: usize = 16

pub const TRANSFORM_MATRIX: usize = 0
pub const TRANSFORM_INVERSE: usize = 64
pub const TRANSFORM_SIZE: usize = 128

pub const TREE_PROBE_SIZE: usize = 20

pub const TRI8_VERTS_V0: usize = 0
pub const TRI8_VERTS_V1: usize = 96
pub const TRI8_VERTS_V2: usize = 192
pub const TRI8_VERTS_SIZE: usize = 288

pub const TRI_QUAD_MESH_N_VERTICES: usize = 0
pub const TRI_QUAD_MESH_CAP_VERTICES: usize = 4
pub const TRI_QUAD_MESH_POSITIONS: usize = 8
pub const TRI_QUAD_MESH_NORMALS: usize = 16
pub const TRI_QUAD_MESH_UV: usize = 24
pub const TRI_QUAD_MESH_N_TRIANGLES: usize = 32
pub const TRI_QUAD_MESH_CAP_TRIANGLES: usize = 36
pub const TRI_QUAD_MESH_TRIANGLES: usize = 40
pub const TRI_QUAD_MESH_N_QUADS: usize = 48
pub const TRI_QUAD_MESH_QUADS: usize = 56
pub const TRI_QUAD_MESH_N_FACES: usize = 64
pub const TRI_QUAD_MESH_SIZE: usize = 80

pub const TRI_RAY_PREP_KX: usize = 0
pub const TRI_RAY_PREP_KY: usize = 8
pub const TRI_RAY_PREP_KZ: usize = 16
pub const TRI_RAY_PREP_OX: usize = 32
pub const TRI_RAY_PREP_OY: usize = 64
pub const TRI_RAY_PREP_OZ: usize = 96
pub const TRI_RAY_PREP_SX: usize = 128
pub const TRI_RAY_PREP_SY: usize = 160
pub const TRI_RAY_PREP_SZ: usize = 192
pub const TRI_RAY_PREP_SIZE: usize = 224

pub const VEC2F_X: usize = 0
pub const VEC2F_Y: usize = 4
pub const VEC2F_SIZE: usize = 8

pub const VEC3F_X: usize = 0
pub const VEC3F_Y: usize = 4
pub const VEC3F_Z: usize = 8
pub const VEC3F_SIZE: usize = 12

pub const VISIBLE_GEOMETRY: usize = 4
pub const VISIBLE_RHO: usize = 64
pub const VISIBLE_SIZE: usize = 80

pub const VOLPATH_RENDER_CTX_SCENE: usize = 0
pub const VOLPATH_RENDER_CTX_HAS_INTERFACE: usize = 8
pub const VOLPATH_RENDER_CTX_DIFFERENTIAL_SCALE: usize = 12
pub const VOLPATH_RENDER_CTX_CAMERA_DIFFERENTIALS: usize = 16
pub const VOLPATH_RENDER_CTX_WORKER_ACCUMULATORS: usize = 64
pub const VOLPATH_RENDER_CTX_SCATTER_ERROR: usize = 72
pub const VOLPATH_RENDER_CTX_SIZE: usize = 80

pub const VOLPATH_SSS_OUT_RADIANCE: usize = 0
pub const VOLPATH_SSS_OUT_BETA: usize = 16
pub const VOLPATH_SSS_OUT_RU: usize = 32
pub const VOLPATH_SSS_OUT_RL: usize = 48
pub const VOLPATH_SSS_OUT_WI: usize = 64
pub const VOLPATH_SSS_OUT_VALID: usize = 76
pub const VOLPATH_SSS_OUT_SIZE: usize = 80

pub const VOLPATH_WORKER_ACC_DIRECT: usize = 0
pub const VOLPATH_WORKER_ACC_TOTAL: usize = 72
pub const VOLPATH_WORKER_ACC_MEDIUM: usize = 144
pub const VOLPATH_WORKER_ACC_SIZE: usize = 192

pub const WELFORD_COUNT: usize = 0
pub const WELFORD_MEAN: usize = 8
pub const WELFORD_SQUARED_ERROR: usize = 16
pub const WELFORD_SIZE: usize = 24

pub const WF_HIT_ITEM_PATH_ID: usize = 0
pub const WF_HIT_ITEM_ORIGIN: usize = 4
pub const WF_HIT_ITEM_DIRECTION: usize = 16
pub const WF_HIT_ITEM_MEDIUM: usize = 28
pub const WF_HIT_ITEM_HIT: usize = 32
pub const WF_HIT_ITEM_INTERACTION: usize = 36
pub const WF_HIT_ITEM_SIZE: usize = 204

pub const WF_PATH_STATE_PIXEL_X: usize = 0
pub const WF_PATH_STATE_PIXEL_Y: usize = 4
pub const WF_PATH_STATE_FILTER_WEIGHT: usize = 8
pub const WF_PATH_STATE_TIME: usize = 12
pub const WF_PATH_STATE_WAVELENGTHS: usize = 16
pub const WF_PATH_STATE_RADIANCE: usize = 48
pub const WF_PATH_STATE_BETA: usize = 64
pub const WF_PATH_STATE_RU: usize = 80
pub const WF_PATH_STATE_RL: usize = 96
pub const WF_PATH_STATE_ETA_SCALE: usize = 112
pub const WF_PATH_STATE_FLAGS: usize = 116
pub const WF_PATH_STATE_DEPTH: usize = 120
pub const WF_PATH_STATE_NON_SPECULAR: usize = 124
pub const WF_PATH_STATE_PREVIOUS_P: usize = 128
pub const WF_PATH_STATE_PREVIOUS_N: usize = 140
pub const WF_PATH_STATE_RAY_DIFFERENTIALS: usize = 152
pub const WF_PATH_STATE_SAMPLER: usize = 168
pub const WF_PATH_STATE_VISIBLE: usize = 800
pub const WF_PATH_STATE_PREVIOUS_NS: usize = 880
pub const WF_PATH_STATE_CAMERA_WEIGHT: usize = 892
pub const WF_PATH_STATE_PREVIOUS_ORIGIN: usize = 896
pub const WF_PATH_STATE_SIZE: usize = 912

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
pub const WF_POOL_CTX_CAMERA_DIFFERENTIALS: usize = 52
pub const WF_POOL_CTX_SIZE: usize = 104

pub const WF_RAY_ITEM_PATH_ID: usize = 0
pub const WF_RAY_ITEM_ORIGIN: usize = 4
pub const WF_RAY_ITEM_DIRECTION: usize = 16
pub const WF_RAY_ITEM_MEDIUM: usize = 28
pub const WF_RAY_ITEM_SIZE: usize = 32

pub const WF_SHADOW_ITEM_PATH_ID: usize = 0
pub const WF_SHADOW_ITEM_ORIGIN: usize = 4
pub const WF_SHADOW_ITEM_DIRECTION: usize = 16
pub const WF_SHADOW_ITEM_TIME: usize = 28
pub const WF_SHADOW_ITEM_MEDIUM: usize = 32
pub const WF_SHADOW_ITEM_NUMERATOR: usize = 48
pub const WF_SHADOW_ITEM_RU: usize = 64
pub const WF_SHADOW_ITEM_TOTAL_LIGHT_PDF: usize = 80
pub const WF_SHADOW_ITEM_SCATTERING_PDF: usize = 84
pub const WF_SHADOW_ITEM_IS_DELTA: usize = 88
pub const WF_SHADOW_ITEM_DEPTH: usize = 92
pub const WF_SHADOW_ITEM_SIZE: usize = 96

pub const WORKER_CTX_GAMUT: usize = 0
pub const WORKER_CTX_RESOLUTION: usize = 4
pub const WORKER_CTX_SCALE: usize = 8
pub const WORKER_CTX_OUTPUT: usize = 16
pub const WORKER_CTX_SIZE: usize = 24
