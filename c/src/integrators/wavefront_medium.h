#pragma once
#include "core/sampling.h"
#include "core/spectrum.h"
#include "scene/scene.h"

/* The same geometric footprint filters every nested amount and the selected
 * child. A zero scale disables filtering, including on shadow queries. */
PBRT_INLINE PbrtMaterialKind wf_resolve_material(const PbrtScene *scene, SurfaceInteraction *si,
                                                  Float diff_scale) {
    const PbrtMaterial *m = pbrt_mat_store_get(&scene->materials, si->material_id);
    if (PBRT_UNLIKELY(m && m->kind == PBRT_MAT_MIX)) {
        if (diff_scale > 0)
            pbrt_si_approximate_differentials(si, &scene->camera, diff_scale);
        else {
            si->dpdx = si->dpdy = vec3_splat(0);
            si->dudx = si->dudy = si->dvdx = si->dvdy = 0;
        }
        si->material_id = pbrt_material_resolve_mix(&scene->materials, &scene->textures,
                                                    si->material_id, si, -PBRT_F(1.0));
        m = pbrt_mat_store_get(&scene->materials, si->material_id);
    }
    if (PBRT_UNLIKELY(scene->force_diffuse))
        return pbrt_material_is_transparent(&scene->materials, si->material_id)
                   ? PBRT_MAT_NONE : PBRT_MAT_DIFFUSE;
    if (PBRT_UNLIKELY(!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX))
        return PBRT_MAT_NONE;
    return m->kind;
}


/* The medium queue keeps the original ray direction for emission MIS
 * and material evaluation. Surface intersections can renormalize wo. */
PBRT_INLINE void wf_prepare_surface_hit(SurfaceInteraction *si, Ray ray) {
    if (ray.medium_id >= 0) si->wo = v3_neg(ray.d);
    if (si->medium_inside == si->medium_outside)
        si->medium_inside = si->medium_outside = ray.medium_id;
}

/* Escaped rays weight the path by the light choice before the directional
 * PDF. Area hits combine the two scalar densities first. */
PBRT_INLINE Float wf_escaped_density(SampledSpectrum r_u, SampledSpectrum r_l,
                                     Float pmf, Float pdf_li) {
    return spec_avg(r_u + (r_l * spec_splat(pmf)) * spec_splat(pdf_li));
}

/* The intersection point can differ from ray(tHit) after refinement.
 * Shadow transmittance stops at that point. Preserve a finite ratio even
 * when either squared length is subnormal or overflowing. */
PBRT_INLINE Float wf_shadow_boundary_parameter(Vec3f o, Vec3f d, Vec3f hit) {
    Vec3f delta = v3_sub(o, hit);
    Float p2 = v3_len_sq(delta), d2 = v3_len_sq(d);
    if (p2 < PBRT_MIN_NORMAL || d2 < PBRT_MIN_NORMAL || cf_isinf(p2) || cf_isinf(d2)) {
        Float ps = v3_max_comp(v3_abs(delta)), ds = v3_max_comp(v3_abs(d));
        if (ps == 0 || ds == 0) return 0;
        return (ps / ds) * (v3_len(v3_div(delta, ps)) / v3_len(v3_div(d, ds)));
    }
    return cf_sqrt(p2) / cf_sqrt(d2);
}

/* SpawnRayTo(Point3f) offsets the origin after forming the direction.
 * A close target can lie inside the hit's error interval. */
PBRT_INLINE Ray wf_shadow_continue(const SurfaceInteraction *si, Vec3f target,
                                   Float time, i32 medium_id) {
    Vec3f d = v3_sub(target, si->p);
    return pbrt_spawn_ray(si->p, si->p_err, si->n, time, d, si_get_medium(si, d, medium_id));
}

PBRT_INLINE i32 wf_sample_medium_mode(Float sa, Float ss, Float maj, Float u) {
    Float pa = sa / maj, ps = ss / maj;
    Float weights[3] = {pa, ps, cf_max(0, 1 - pa - ps)};
    return pbrt_sample_discrete(weights, 3, u, nullptr, nullptr);
}
