/*
 * apps/pbrt_main.c — Zero-CRT, Zero-libc C23 PBRT-v4 CLI Driver (`pbrt`)
 *
 * Full CLI parity with pbrt-v4 / pbrt-ll:
 *   --spp, --outfile, --cropwindow, --pixelbounds, --pixel, --nthreads, --seed,
 *   --quick, --quiet, --stats, --wavefront, --disable-pixel-jitter,
 *   --disable-wavelength-jitter, --disable-texture-filtering, --force-diffuse,
 *   --displacement-edge-scale, --format, --upgrade, --toply, --help
 */
#include "integrators/integrator.h"
#include "integrators/function.h"
#include "scene/number.h"
#include "sys/display.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"

static void pbrt_usage(const char *msg) {
    if (msg && msg[0])
        c_eprintf("pbrt: %s\n\n", msg);
    c_eprintf(
        "usage: pbrt [<options>] <filename.pbrt...>\n"
        "\n"
        "Rendering options:\n"
        "  --cropwindow <x0,x1,y0,y1>    Specify an image crop window w.r.t. [0,1]^2.\n"
        "  --disable-image-textures      Always return the average color of image textures.\n"
        "  --disable-pixel-jitter        Always sample pixels at their centers.\n"
        "  --disable-texture-filtering   Point-sample all textures.\n"
        "  --disable-wavelength-jitter   Always sample the same 4 wavelengths of light.\n"
        "  --display-server <host:port>  Send final image to a tev display server.\n"
        "  --displacement-edge-scale <s> Scale target triangle edge length (Default: 1).\n"
        "  --force-diffuse               Convert all materials to be diffuse.\n"
        "  --help                        Print this help text.\n"
        "  --nthreads <num>              Use specified number of threads.\n"
        "  --outfile <filename>          Write the final image to the given filename.\n"
        "  --pixel <x,y>                 Render just the specified pixel.\n"
        "  --pixelbounds <x0,x1,y0,y1>   Specify an image crop window in pixels.\n"
        "  --quick                       Reduce quality settings for quick rendering.\n"
        "  --quiet                       Suppress non-error output.\n"
        "  --render-coord-sys <name>     Coordinate system for rendering (camera, cameraworld, world).\n"
        "  --seed <n>                    Set RNG seed (Default: 0).\n"
        "  --spp <n>                     Override pixel sample count.\n"
        "  --stats                       Print rendering statistics after completion.\n"
        "  --compact-meshes              Release redundant CPU mesh positions (default).\n"
        "  --no-compact-meshes           Keep original mesh positions.\n"
        "  --wavefront                   Use CPU Tiled Wavefront volumetric path integrator.\n"
        "\n"
        "Reformatting options:\n"
        "  --format                      Print reformatted scene to stdout.\n"
        "  --toply                       Print reformatted scene and export meshes to PLY.\n"
        "  --upgrade                     Upgrade a pbrt-v3 scene to pbrt-v4 format.\n");
}

static bool parse_cli_token(const char *s, usize len, Float *out) {
    if (pbrt_parse_cli_float(s, len, out)) return true;
    // Keep the C driver's explicit inf/infinity/nan spellings. Numeric
    // overflow must not masquerade as a literal infinity.
    const char *p = s;
    while (*p == ' ' || (*p >= '\t' && *p <= '\r')) ++p;
    if (*p == '-' || *p == '+') ++p;
    if ((*p | 32) != 'i' && (*p | 32) != 'n') return false;
    const char *end = nullptr;
    f64 value = c_strtod(s, &end);
    if (end != s + len) return false;
    *out = (Float)value;
    return true;
}

static bool parse_csv_floats(const char *s, Float *out, i32 expected) {
    const char *p = s;
    for (i32 i = 0; i < expected; ++i) {
        const char *first = p;
        while (*p && *p != ',') ++p;
        if (!parse_cli_token(first, (usize)(p - first), &out[i])) return false;
        if (i + 1 < expected) {
            if (*p != ',') return false;
            ++p;
        }
    }
    return *p == '\0';
}

static bool parse_csv_ints(const char *s, i32 *out, i32 expected) {
    const char *p = s;
    for (i32 i = 0; i < expected; ++i) {
        const char *end = nullptr;
        i64 v = c_strtoll(p, &end, 10);
        if (!end || end == p) return false;
        out[i] = (i32)v;
        p = end;
        if (i + 1 < expected) {
            if (*p != ',') return false;
            ++p;
        }
    }
    return *p == '\0';
}

/* Match v4 normalizeArg. Only an option name may end at '='; a boolean
 * value must match in full, including any additional '=' characters. */
static bool match_normalized(const char *arg, const char *name, const char **out_eq_val) {
    for (;;) {
        while (*arg == '-' || *arg == '_') ++arg;
        while (*name == '-' || *name == '_') ++name;
        if (!*name) {
            if (!out_eq_val) return !*arg;
            if (*arg && *arg != '=') return false;
            *out_eq_val = *arg ? arg + 1 : nullptr;
            return true;
        }
        char c = *arg;
        if ('A' <= c && c <= 'Z') c += 'a' - 'A';
        if (c != *name) return false;
        ++arg;
        ++name;
    }
}

static bool match_flag(const char *arg, const char *name, const char **out_eq_val) {
    return *arg == '-' && match_normalized(arg, name, out_eq_val);
}

static bool consume_value(int argc, char **argv, int *idx, const char *eq_val,
                          const char *flag_name, const char **out_val) {
    if (eq_val) {
        *out_val = eq_val;
        return true;
    }
    if (*idx + 1 >= argc) {
        c_eprintf("pbrt: missing value after --%s\n", flag_name);
        return false;
    }
    *out_val = argv[++(*idx)];
    return true;
}

static const char *integrator_kind_name(PbrtIntegratorKind k, bool wf) {
    if (wf) return "wavefront";
    switch (k) {
    case PBRT_INTEGRATOR_VOLPATH:        return "volpath";
    case PBRT_INTEGRATOR_PATH:           return "path";
    case PBRT_INTEGRATOR_BDPT:           return "bdpt";
    case PBRT_INTEGRATOR_LIGHTPATH:      return "lightpath";
    case PBRT_INTEGRATOR_MLT:            return "mlt";
    case PBRT_INTEGRATOR_SPPM:           return "sppm";
    case PBRT_INTEGRATOR_AO:             return "ao";
    case PBRT_INTEGRATOR_SIMPLE_PATH:    return "simplepath";
    case PBRT_INTEGRATOR_SIMPLE_VOLPATH: return "simplevolpath";
    case PBRT_INTEGRATOR_RANDOM_WALK:    return "randomwalk";
    case PBRT_INTEGRATOR_FUNCTION:       return "function";
    }
    return "volpath";
}

static bool dispatch_integrator(PbrtScene *scene, const PbrtSceneOptions *opts,
                                PbrtRenderStats *stats) {
    memset(stats, 0, sizeof(*stats));
    if (scene->use_wavefront || opts->use_wavefront) {
        pbrt_integrate_wavefront(scene, opts, stats);
        return true;
    }
    switch (scene->integrator.kind) {
    case PBRT_INTEGRATOR_VOLPATH:
        pbrt_integrate_volpath(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_PATH:
        pbrt_integrate_path(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_BDPT:
        pbrt_integrate_bdpt(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_LIGHTPATH:
        pbrt_integrate_lightpath(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_MLT:
        pbrt_integrate_mlt(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_SPPM:
        pbrt_integrate_sppm(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_AO:
        pbrt_integrate_ao(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_SIMPLE_PATH:
        pbrt_integrate_simple_path(scene, opts, stats);
        break;
    case PBRT_INTEGRATOR_SIMPLE_VOLPATH:
        return pbrt_integrate_simple_volpath(scene, opts, stats);
    case PBRT_INTEGRATOR_FUNCTION: // Handles its own report and preview before dispatch.
        break;
    case PBRT_INTEGRATOR_RANDOM_WALK:
        pbrt_integrate_random_walk(scene, opts, stats);
        break;
    }
    return true;
}

int c_main(int argc, char **argv) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.compact_meshes = true;  /* Render CLI only; library callers may need indexed positions. */
    bool do_format = false;
    bool do_upgrade = false;
    bool do_toply = false;
    bool print_stats = false;
    bool has_pixel_material = false;
    Point2i pixel_material = { 0, 0 };
    const char *display_server = nullptr;

    /* A bare boolean never consumes the next argument. Null targets are
     * recognized v4 options that this port currently warns about. */
    const struct {
        const char *name;
        bool *target;
    } bool_options[] = {
        { "disable-image-textures", &opts.disable_image_textures },
        { "disable-pixel-jitter", &opts.disable_pixel_jitter },
        { "disable-texture-filtering", &opts.disable_texture_filtering },
        { "disable-wavelength-jitter", &opts.disable_wavelength_jitter },
        { "force-diffuse", &opts.force_diffuse },
        { "format", &do_format },
        { "quick", &opts.quick_render },
        { "quiet", &opts.quiet },
        { "stats", &print_stats },
        { "toply", &do_toply },
        { "upgrade", &do_upgrade },
        { "wavefront", &opts.use_wavefront },
        { "log-utilization", nullptr },
        { "pixelstats", nullptr },
        { "write-partial-images", nullptr },
    };

    const char *filenames[256];
    u32 n_files = 0;

    for (int i = 1; i < argc; ++i) {
        const char *arg = argv[i];
        if (arg[0] != '-' || (arg[0] == '-' && arg[1] == '\0')) {
            if (n_files < ARRAY_LEN(filenames))
                filenames[n_files++] = arg;
            continue;
        }

        const char *eq = nullptr;
        const char *val = nullptr;

        if (match_flag(arg, "help", &eq) || match_flag(arg, "h", &eq)) {
            pbrt_usage(nullptr);
            return 0;
        } else if (match_flag(arg, "cropwindow", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "cropwindow", &val)) return 1;
            Float c[4];
            if (!parse_csv_floats(val, c, 4)) {
                pbrt_usage("invalid --cropwindow (expected x0,x1,y0,y1)");
                return 1;
            }
            opts.has_crop_window = true;
            opts.crop_window = (Bounds2f){ { c[0], c[2] }, { c[1], c[3] } };
        } else if (match_flag(arg, "pixelbounds", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "pixelbounds", &val)) return 1;
            i32 p[4];
            if (!parse_csv_ints(val, p, 4)) {
                pbrt_usage("invalid --pixelbounds (expected x0,x1,y0,y1)");
                return 1;
            }
            opts.has_pixel_bounds = true;
            opts.pixel_bounds = (Bounds2i){ { p[0], p[2] }, { p[1], p[3] } };
        } else if (match_flag(arg, "pixel", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "pixel", &val)) return 1;
            i32 p[2];
            if (!parse_csv_ints(val, p, 2)) {
                pbrt_usage("invalid --pixel (expected x,y)");
                return 1;
            }
            opts.has_pixel_bounds = true;
            opts.pixel_bounds = (Bounds2i){ { p[0], p[1] }, { p[0] + 1, p[1] + 1 } };
        } else if (match_flag(arg, "spp", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "spp", &val)) return 1;
            const char *end = nullptr;
            opts.spp_override = (i32)c_strtoll(val, &end, 10);
            if (!end || *end != '\0' || opts.spp_override <= 0) {
                pbrt_usage("invalid --spp value");
                return 1;
            }
        } else if (match_flag(arg, "nthreads", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "nthreads", &val)) return 1;
            const char *end = nullptr;
            opts.n_threads = (i32)c_strtoll(val, &end, 10);
            if (!end || *end != '\0') {
                pbrt_usage("invalid --nthreads value");
                return 1;
            }
        } else if (match_flag(arg, "seed", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "seed", &val)) return 1;
            const char *end = nullptr;
            opts.seed = (i32)c_strtoll(val, &end, 10);
            if (!end || *end != '\0') {
                pbrt_usage("invalid --seed value");
                return 1;
            }
        } else if (match_flag(arg, "outfile", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "outfile", &val)) return 1;
            opts.outfile_override = val;
        } else if (match_flag(arg, "displacement-edge-scale", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "displacement-edge-scale", &val)) return 1;
            if (!parse_cli_token(val, strlen(val), &opts.displacement_edge_scale) ||
                opts.displacement_edge_scale <= PBRT_F(0.0)) {
                pbrt_usage("invalid --displacement-edge-scale value");
                return 1;
            }
        } else if (match_flag(arg, "compact-meshes", &eq)) {
            opts.compact_meshes = true;
        } else if (match_flag(arg, "no-compact-meshes", &eq)) {
            opts.compact_meshes = false;
        } else if (match_flag(arg, "pixelmaterial", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "pixelmaterial", &val)) return 1;
            i32 pm[2];
            if (!parse_csv_ints(val, pm, 2)) {
                pbrt_usage("invalid --pixelmaterial (expected x,y)");
                return 1;
            }
            has_pixel_material = true;
            pixel_material = (Point2i){ pm[0], pm[1] };
        } else if (match_flag(arg, "render-coord-sys", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "render-coord-sys", &val)) return 1;
            if (c_streq(val, "camera"))           opts.render_coord_sys = PBRT_RENDER_CS_CAMERA;
            else if (c_streq(val, "cameraworld")) opts.render_coord_sys = PBRT_RENDER_CS_CAMERA_WORLD;
            else if (c_streq(val, "world"))       opts.render_coord_sys = PBRT_RENDER_CS_WORLD;
            else {
                pbrt_usage("invalid --render-coord-sys (expected camera, cameraworld, or world)");
                return 1;
            }
        } else if (match_flag(arg, "display-server", &eq)) {
            if (!consume_value(argc, argv, &i, eq, "display-server", &val)) return 1;
            display_server = val;
        } else if (match_flag(arg, "log-level", &eq) ||
                   match_flag(arg, "log-file", &eq) ||
                   match_flag(arg, "mse-reference-image", &eq) ||
                   match_flag(arg, "mse-reference-out", &eq) ||
                   match_flag(arg, "debugstart", &eq)) {
            if (!consume_value(argc, argv, &i, eq, arg, &val)) return 1;
            c_eprintf("pbrt: warning: option %s is not supported in pbrt-c (ignored)\n", arg);
        } else {
            usize j = 0;
            while (j < ARRAY_LEN(bool_options) && !match_flag(arg, bool_options[j].name, &eq))
                ++j;
            if (j == ARRAY_LEN(bool_options)) {
                c_eprintf("pbrt: unknown argument \"%s\"\n", arg);
                pbrt_usage(nullptr);
                return 1;
            }
            bool enabled = true;
            if (eq) {
                enabled = match_normalized(eq, "true", nullptr);
                if (!enabled && !match_normalized(eq, "false", nullptr)) {
                    c_eprintf("pbrt: invalid value \"%s\" for --%s argument\n", eq, bool_options[j].name);
                    return 1;
                }
            }
            if (bool_options[j].target)
                *bool_options[j].target = enabled;
            else
                c_eprintf("pbrt: warning: option %s is not supported in pbrt-c (ignored)\n", arg);
        }
    }

    if (n_files == 0) {
        filenames[n_files++] = "-";
    }

    /* Formatting / Upgrade / ToPly mode (no rendering) */
    if (do_format || do_upgrade || do_toply) {
        PbrtFormatConfig fcfg;
        memset(&fcfg, 0, sizeof(fcfg));
        fcfg.upgrade = do_upgrade;
        fcfg.to_ply = do_toply;
        fcfg.ply_min_indices = 500;
        fcfg.ply_dir = ".";
        fcfg.ply_prefix = "mesh";
        fcfg.out_fd = 1;
        fcfg.capture_to_buf = false;

        PbrtParserTarget target;
        PbrtFormatState *fs = pbrt_format_target_init(&target, &fcfg);
        if (!fs) {
            c_eprintf("pbrt: failed to initialize formatter\n");
            return 1;
        }
        PbrtParseError err;
        memset(&err, 0, sizeof(err));
        bool ok = pbrt_parse_files(filenames, n_files, &target, &err);
        pbrt_format_target_destroy(fs);
        if (!ok) {
            c_eprintf("pbrt: %s:%d:%d: %s\n",
                      err.loc.filename ? err.loc.filename : "<input>",
                      err.loc.line, err.loc.column,
                      err.message[0] ? err.message : "parse error");
            return 1;
        }
        return 0;
    }

    f64 t_total_start = sys_time_sec();
    sys_parallel_init(opts.n_threads);

    if (!opts.quiet) {
        c_printf("pbrt-c (C23 Zero-CRT, %d threads)\n", sys_parallel_nthreads());
    }

    PbrtScene scene;
    PbrtParseError err;
    memset(&scene, 0, sizeof(scene));
    memset(&err, 0, sizeof(err));

    if (!pbrt_scene_build_file(filenames[0], &opts, &scene, &err)) {
        c_eprintf("pbrt: %s:%d:%d: %s\n",
                  err.loc.filename ? err.loc.filename : filenames[0],
                  err.loc.line, err.loc.column,
                  err.message[0] ? err.message : "failed to build scene");
        sys_parallel_cleanup();
        return 1;
    }

    if ((scene.use_wavefront || opts.use_wavefront) && scene.force_diffuse) {
        c_eprintf("pbrt: The wavefront integrator does not support --force-diffuse.\n");
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return 1;
    }
    i32 eff_spp = (opts.spp_override > 0) ? opts.spp_override : scene.sampler.spp;
    if (opts.quick_render && opts.spp_override <= 0)
        eff_spp = i32_max(1, eff_spp / 4);

    if (!opts.quiet) {
        c_printf("Scene: %dx%d, %d spp, integrator=%s, lights=%d, shapes=%lld, inst=%lld "
                 "(parse %.3fs, build %.3fs, bvh %.3fs)\n",
                 scene.film.full_resolution.x, scene.film.full_resolution.y, eff_spp,
                 integrator_kind_name(scene.integrator.kind, scene.use_wavefront || opts.use_wavefront),
                 scene.n_lights, (long long)scene.n_shapes, (long long)scene.n_instances,
                 scene.parse_time_sec, scene.build_time_sec, scene.bvh_time_sec);
    }

    if (has_pixel_material) {
        PbrtCameraSample cs = {
            .p_film = vec2((f32)pixel_material.x + 0.5f, (f32)pixel_material.y + 0.5f),
            .p_lens = vec2(0.5f, 0.5f),
            .time = 0.5f,
            .filter_weight = 1.0f
        };
        SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene.film, 0.5f);
        Ray ray;
        f32 w = pbrt_camera_generate_ray(&scene.camera, cs, &swl, &ray);
        if (w <= 0.0f) {
            c_eprintf("pbrt: unable to generate camera ray for (%d,%d)\n",
                      pixel_material.x, pixel_material.y);
        } else {
            Vec3f cam_o = ray.o;
            for (i32 depth = 1; depth <= 6; ++depth) {
                SurfaceInteraction si;
                Float t_hit = 0.0;
                if (!pbrt_scene_intersect(&scene, ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit)) {
                    if (depth == 1) c_printf("No geometry visible at (%d,%d)\n",
                                             pixel_material.x, pixel_material.y);
                    break;
                }
                Vec3f wp = xf_point(&scene.world_from_render, si.p);
                Vec3f wn = v3_norm(xf_normal(&scene.world_from_render, si.n));
                Vec3f wns = v3_norm(xf_normal(&scene.world_from_render, si.shading.n));
                const PbrtMaterial *mat = pbrt_mat_store_get(&scene.materials, si.material_id);
                c_printf("Intersection depth %d\n", depth);
                c_printf("World-space p: [ %g, %g, %g ]\n", (f64)wp.x, (f64)wp.y, (f64)wp.z);
                c_printf("World-space n: [ %g, %g, %g ]\n", (f64)wn.x, (f64)wn.y, (f64)wn.z);
                c_printf("World-space ns: [ %g, %g, %g ]\n", (f64)wns.x, (f64)wns.y, (f64)wns.z);
                c_printf("Distance from camera: %g\n", (f64)v3_dist(si.p, cam_o));
                c_printf("mat_id=%d kind=%d area_light_id=%d uv=(%g,%g) med=(%d,%d)\n\n",
                         si.material_id, mat ? (i32)mat->kind : -1, si.area_light_id,
                         (f64)si.uv.x, (f64)si.uv.y, si.medium_inside, si.medium_outside);
                ray = pbrt_spawn_ray(si.p, si.p_err, si.n, ray.time, ray.d, ray.medium_id);
            }
        }
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return 0;
    }

    if (scene.integrator.kind == PBRT_INTEGRATOR_FUNCTION && !scene.use_wavefront && !opts.use_wavefront) {
        bool written = pbrt_integrate_function(&scene);
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return written ? 0 : 1;
    }

    bool sppm = scene.integrator.kind == PBRT_INTEGRATOR_SPPM &&
                !scene.use_wavefront && !opts.use_wavefront;
    if (sppm && scene.film.kind == PBRT_FILM_SPECTRAL) {
        c_eprintf("pbrt: SPPM does not support spectral film\n");
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return 1;
    }

    PbrtRenderStats stats;
    f64 t_render_start = sys_time_sec();
    if (!dispatch_integrator(&scene, &opts, &stats)) {
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return 1;
    }
    f64 t_render_elapsed = sys_time_sec() - t_render_start;
    if (stats.render_time_sec <= 0.0)
        stats.render_time_sec = t_render_elapsed;

    const char *out_path = opts.outfile_override ? opts.outfile_override
                         : (scene.out_filename ? scene.out_filename : "pbrt.exr");

    scene.film.render_time_sec = (f32)stats.render_time_sec;
    scene.film.spp = eff_spp;

    f64 t_write_start = sys_time_sec();
    bool wrote = sppm ? pbrt_film_write_float_rgb(&scene.film, out_path, stats.splat_scale)
                      : pbrt_film_write_image(&scene.film, out_path, stats.splat_scale);
    f64 t_write_elapsed = sys_time_sec() - t_write_start;

    if (!wrote) {
        c_eprintf("pbrt: failed to write image \"%s\"\n", out_path);
        pbrt_scene_destroy(&scene);
        sys_parallel_cleanup();
        return 1;
    }

    if (display_server) {
        i32 fw = scene.film.width;
        i32 fh = scene.film.height;
        usize npix = (fw > 0 && fh > 0) ? (usize)fw * (usize)fh : 0u;
        f32 *disp_rgb = npix > 0 ? (f32 *)sys_alloc(npix * 3u * sizeof(f32)) : nullptr;
        bool sent = false;
        if (disp_rgb) {
            for (i32 y = 0; y < fh; ++y) {
                for (i32 x = 0; x < fw; ++x) {
                    Point2i p = pt2i(scene.film.pixel_bounds.pmin.x + x,
                                     scene.film.pixel_bounds.pmin.y + y);
                    Vec3f rgb = pbrt_film_get_pixel_rgb(&scene.film, p, stats.splat_scale);
                    usize off = ((usize)y * (usize)fw + (usize)x) * 3u;
                    disp_rgb[off + 0] = rgb.x;
                    disp_rgb[off + 1] = rgb.y;
                    disp_rgb[off + 2] = rgb.z;
                }
            }
            sent = pbrt_display_send_rgb(display_server, out_path, disp_rgb, fw, fh, 3);
            sys_free(disp_rgb);
        }
        if (!sent) {
            c_eprintf("pbrt: warning: failed to send image to display server \"%s\"\n",
                      display_server);
        }
    }

    f64 t_total = sys_time_sec() - t_total_start;
    if (!opts.quiet || print_stats) {
        c_printf("Rendering finished in %.3fs (write %.3fs, total %.3fs, peak RSS %.1f MB) -> %s\n",
                 stats.render_time_sec, t_write_elapsed, t_total, sys_peak_rss_mb(), out_path);
        if (print_stats) {
            c_printf("Mesh compaction option: %s\n", opts.compact_meshes ? "on" : "off");
            c_printf("  total_rays=%lld samples=%lld\n",
                     (long long)stats.total_rays, (long long)stats.samples_completed);
        }
    }

    pbrt_scene_destroy(&scene);
    sys_parallel_cleanup();
    return 0;
}
