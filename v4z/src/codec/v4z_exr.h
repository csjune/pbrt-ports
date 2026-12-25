// v4z/src/codec/v4z_exr.h — Full-metadata Zero-CRT OpenEXR reader/writer interface for v4z.
#pragma once

#include "sys/types.h"

V4Z_EXTERN_C_BEGIN

typedef struct {
    char *name;
    char *value;
} V4zExrStrAttr;

typedef struct {
    char  *name;
    char **values;
    i32    count;
} V4zExrStrVecAttr;

typedef struct {
    i32              width;
    i32              height;
    i32              n_channels;
    i32              pixel_type; // 1 = HALF, 2 = FLOAT
    char           **channel_names;
    u16             *pixels_half;  // non-null when pixel_type == 1
    f32             *pixels_float; // non-null when pixel_type == 2

    i32              dw_min_x, dw_min_y, dw_max_x, dw_max_y;
    i32              disp_min_x, disp_min_y, disp_max_x, disp_max_y;

    bool             has_render_time;
    f32              render_time_sec;
    bool             has_spp;
    i32              spp;
    bool             has_mse;
    f32              mse;
    bool             has_world_to_camera;
    f32              world_to_camera[16];
    bool             has_world_to_ndc;
    f32              world_to_ndc[16];
    bool             has_chromaticities;
    f32              chroma[8];

    V4zExrStrAttr   *strings;
    i32              n_strings;
    V4zExrStrVecAttr *string_vectors;
    i32              n_string_vectors;
} V4zExrImage;

typedef struct {
    const char *name;
    const char *value;
} V4zExrStrAttrIn;

typedef struct {
    const char        *name;
    const char *const *values;
    i32                count;
} V4zExrStrVecAttrIn;

typedef struct {
    i32                     width;
    i32                     height;
    i32                     n_channels;
    const char *const      *channel_names;
    bool                    is_half;
    const u16              *pixels_half;
    const f32              *pixels_float;

    i32                     dw[4];   // inclusive min_x, min_y, max_x, max_y
    i32                     disp[4]; // inclusive min_x, min_y, max_x, max_y

    bool                    has_render_time;
    f32                     render_time_sec;
    bool                    has_spp;
    i32                     spp;
    bool                    has_mse;
    f32                     mse;
    bool                    has_world_to_camera;
    f32                     world_to_camera[16];
    bool                    has_world_to_ndc;
    f32                     world_to_ndc[16];
    bool                    has_chromaticities;
    f32                     chroma[8];

    const V4zExrStrAttrIn    *strings;
    i32                       n_strings;
    const V4zExrStrVecAttrIn *string_vectors;
    i32                       n_string_vectors;
} V4zExrWriteSpec;

bool v4z_exr_read_full(const char *path, V4zExrImage *out, char *err_buf, usize err_cap);
void v4z_exr_image_free(V4zExrImage *img);
bool v4z_exr_write_full(const char *path, const V4zExrWriteSpec *spec, char *err_buf, usize err_cap);

V4Z_EXTERN_C_END
