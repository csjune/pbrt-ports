; SPDX-License-Identifier: Apache-2.0
; Closest-hit and shadow queries must agree at the closed initial endpoint.
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }

declare i32 @pbrt_bvh_build(ptr, ptr, i32)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare void @pbrt_bvh_free(ptr)
declare float @lml_next_float_down(float) nounwind memory(none)
declare void @lml_test_record(ptr, i32)

@indices = private constant [6 x i32] [i32 0, i32 1, i32 2, i32 3, i32 4, i32 5], align 8
@slab_name = private unnamed_addr constant [29 x i8] c"intersection/subnormal_slabs\00"
@slab_points = private constant [9 x float] [
  float 0.0, float 2.0, float -1.0,
  float 1.0, float 2.0, float 0.0,
  float 0.0, float 2.0, float 1.0
], align 8
@slab = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @slab_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, align 8
@flat_name = private unnamed_addr constant [22 x i8] c"intersection/tie_flat\00"
@flat_points = private constant [18 x float] [
  float -3.0, float -1.0, float 4.0,
  float 1.0, float -1.0, float 4.0,
  float 0.0, float 2.0, float 4.0,
  float -1.0, float -1.0, float 4.0,
  float 3.0, float -1.0, float 4.0,
  float 0.0, float 2.0, float 4.0
], align 8
@flat = private constant %struct.PbrtTriMesh { i32 6, i32 2, ptr @flat_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, align 8
@slope_name = private unnamed_addr constant [23 x i8] c"intersection/tie_slope\00"
@slope_points = private constant [18 x float] [
  float -3.0, float -1.0, float 2.5,
  float 1.0, float -1.0, float 4.5,
  float 0.0, float 2.0, float 4.0,
  float -1.0, float -1.0, float 3.5,
  float 3.0, float -1.0, float 5.5,
  float 0.0, float 2.0, float 4.0
], align 8
@slope = private constant %struct.PbrtTriMesh { i32 6, i32 2, ptr @slope_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, align 8

define internal i1 @check_ray(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t, i32 %face) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t, ptr %si)
  %any = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t)
  %prev = call float @lml_next_float_down(float %t)
  %before = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %prev)
  %equal = icmp eq i32 %hit, %any
  %expect = icmp sge i32 %face, 0
  %found = icmp ne i32 %hit, 0
  %matches = icmp eq i1 %expect, %found
  %a = and i1 %equal, %matches
  %short = icmp eq i32 %before, 0
  %ok = and i1 %a, %short
  br i1 %found, label %verify, label %miss
miss:
  ret i1 %ok
verify:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %fp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %actual = load float, ptr %tp, align 4
  %id = load i32, ptr %fp, align 4
  %same_t = fcmp oeq float %actual, %t
  %same_id = icmp eq i32 %id, %face
  %b = and i1 %same_id, %same_t
  %hit_ok = and i1 %ok, %b
  %far = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %far_id = load i32, ptr %fp, align 4
  %far_t = load float, ptr %tp, align 4
  %far_present = icmp ne i32 %far, 0
  %far_t_ok = fcmp oeq float %far_t, %t
  %far_id_ok = icmp eq i32 %far_id, %face
  %c = and i1 %far_present, %far_t_ok
  %d = and i1 %c, %far_id_ok
  %both = and i1 %hit_ok, %d
  ret i1 %both
}

; A nonzero direction whose reciprocal overflows can still cross x=0.
define internal i1 @slab_ray(ptr %bvh, float %o, float %d, i32 %face) nounwind {
entry:
  %ox = fmul float %o, f0x00080000
  %dx = fmul float %d, f0x00080000
  %ro = insertvalue %struct.Vec3f zeroinitializer, float %ox, 0
  %rd = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, float %dx, 0
  %ok = call i1 @check_ray(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, i32 %face)
  ret i1 %ok
}

@kd_slab_name = private unnamed_addr constant [32 x i8] c"intersection/kd_subnormal_slabs\00"
declare void @pbrt_kdtree_build(ptr, ptr, i32, ptr, i32, ptr, i32)

define internal i32 @check_slabs(i1 %kd) nounwind {
entry:
  %bvh = alloca %struct.PbrtBVH, align 16
  br i1 %kd, label %build_kd, label %build_bvh

build_kd:
  call void @pbrt_kdtree_build(ptr %bvh, ptr @slab, i32 1, ptr null, i32 0, ptr null, i32 0)
  br label %query

build_bvh:
  %built = call i32 @pbrt_bvh_build(ptr %bvh, ptr @slab, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  ret i32 0
query:
  %v0 = call i1 @slab_ray(ptr %bvh, float -1.0, float 1.0, i32 0)
  %v1 = call i1 @slab_ray(ptr %bvh, float 1.0, float -1.0, i32 -1)
  %ok1 = and i1 %v0, %v1
  %v2 = call i1 @slab_ray(ptr %bvh, float 3.0, float -1.0, i32 0)
  %ok2 = and i1 %ok1, %v2
  %v3 = call i1 @slab_ray(ptr %bvh, float 0.0, float 1.0, i32 0)
  %ok3 = and i1 %ok2, %v3
  %v4 = call i1 @slab_ray(ptr %bvh, float 0.0, float -1.0, i32 -1)
  %ok4 = and i1 %ok3, %v4
  %v5 = call i1 @slab_ray(ptr %bvh, float 0.0, float 0.0, i32 0)
  %ok5 = and i1 %ok4, %v5
  %v6 = call i1 @slab_ray(ptr %bvh, float -1.0, float 0.0, i32 -1)
  %ok6 = and i1 %ok5, %v6

  call void @pbrt_bvh_free(ptr %bvh)
  %rc = zext i1 %ok6 to i32
  ret i32 %rc
}

@kd_siblings_name = private unnamed_addr constant [34 x i8] c"intersection/kd_coplanar_siblings\00"
@sibling_indices = private constant [12 x i32] [i32 0, i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8, i32 9, i32 10, i32 11], align 8
@sibling_points = private constant [36 x float] [
  float 0.0, float 2.0, float -1.0, float 1.0, float 2.0, float 0.0, float 0.0, float 2.0, float 1.0,
  float 0.0, float 3.0, float -1.0, float -8.0, float 3.0, float 0.0, float 0.0, float 3.0, float 1.0,
  float 0.0, float 5.0, float -1.0, float -8.0, float 5.0, float 0.0, float 0.0, float 5.0, float 1.0,
  float 0.0, float 7.0, float -1.0, float -8.0, float 7.0, float 0.0, float 0.0, float 7.0, float 1.0
], align 8
@siblings = private constant %struct.PbrtTriMesh { i32 12, i32 4, ptr @sibling_points, ptr null, ptr null, ptr @sibling_indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, align 8

; A far pending child cannot hide a closer coplanar sibling.
define internal i32 @kd_siblings() nounwind {
entry:
  %tree = alloca %struct.PbrtBVH, align 16
  call void @pbrt_kdtree_build(ptr %tree, ptr @siblings, i32 1, ptr null, i32 0, ptr null, i32 0)
  %rd = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 1
  %l = insertvalue %struct.Vec3f zeroinitializer, float -0.125, 0
  %r = insertvalue %struct.Vec3f zeroinitializer, float 0.125, 0
  %center = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float 2.0, i32 0)
  %left = call i1 @check_ray(ptr %tree, %struct.Vec3f %l, %struct.Vec3f %rd, float 3.0, i32 1)
  %right = call i1 @check_ray(ptr %tree, %struct.Vec3f %r, %struct.Vec3f %rd, float 2.0, i32 0)
  call void @pbrt_bvh_free(ptr %tree)
  %lr = and i1 %left, %right
  %ok = and i1 %center, %lr
  %result = zext i1 %ok to i32
  ret i32 %result
}

; Equal-distance flat and tilted leaves have different entry distances.
; A flat second leaf starts at the current limit. A tilted one can replace it.
define internal i32 @check_tie(ptr %mesh, i32 %left, i32 %right) nounwind {
entry:
  %bvh = alloca %struct.PbrtBVH, align 16
  %built = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  ret i32 0
query:
  %a = call i1 @check_ray(ptr %bvh, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, %struct.Vec3f { float 0.25, float 0.0, float 1.0 }, float 4.0, i32 %left)
  %b = call i1 @check_ray(ptr %bvh, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, %struct.Vec3f { float -0.25, float 0.0, float 1.0 }, float 4.0, i32 %right)
  call void @pbrt_bvh_free(ptr %bvh)
  %ok = and i1 %a, %b
  %rc = zext i1 %ok to i32
  ret i32 %rc
}

declare float @pbrt_cpu_ldexpf(float, i32)
declare float @pbrt_tri_area(ptr, i32)
declare float @pbrt_tri_sample_area(ptr, i32, %struct.Vec2f, ptr, ptr)
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_tri_intersect_p(ptr, i32, %struct.Vec3f, %struct.Vec3f, float)

; Recover a transverse width smaller than the translation ulp. Check area
; and normals independently of both closest-hit and shadow traversal.
define internal i32 @projected(i32 %power) nounwind {
entry:
  %points = alloca [3 x %struct.Vec3f], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %tree = alloca %struct.PbrtBVH, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  %pt = alloca %struct.Vec3f, align 8
  %normal = alloca %struct.Vec3f, align 8
  %h = call float @pbrt_cpu_ldexpf(float 1.0, i32 %power)
  %neg = fneg float %h
  %low = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, float %neg, 1
  %a = insertvalue %struct.Vec3f %low, float %neg, 0
  %b = insertvalue %struct.Vec3f %low, float %h, 0
  %c = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, float %h, 1
  %bp = getelementptr %struct.Vec3f, ptr %points, i32 1
  %cp = getelementptr %struct.Vec3f, ptr %points, i32 2
  store %struct.Vec3f %a, ptr %points, align 4
  store %struct.Vec3f %b, ptr %bp, align 4
  store %struct.Vec3f %c, ptr %cp, align 4
  %template = load %struct.PbrtTriMesh, ptr @slab, align 8
  %m = insertvalue %struct.PbrtTriMesh %template, ptr %points, 2
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  %built = call i32 @pbrt_bvh_build(ptr %tree, ptr %mesh, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %sample, label %fail
fail:
  ret i32 0
sample:
  %twice = mul i32 %power, 2
  %area = call float @pbrt_cpu_ldexpf(float 2.0, i32 %twice)
  %expected = fdiv float 1.0, %area
  %actual = call float @pbrt_tri_area(ptr %mesh, i32 0)
  %pdf = call float @pbrt_tri_sample_area(ptr %mesh, i32 0, %struct.Vec2f { float 0.25, float 0.5 }, ptr %pt, ptr %normal)
  %nzp = getelementptr %struct.Vec3f, ptr %normal, i64 0, i32 2
  %nz = load float, ptr %nzp, align 4
  %n_ok = fcmp oeq float %nz, 1.0
  %area_ok = fcmp oeq float %actual, %area
  %pdf_ok = fcmp oeq float %pdf, %expected
  %ro = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 1
  %rd = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, float 2.0, 2
  %off = insertvalue %struct.Vec3f %ro, float %h, 0
  %hit = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 1.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  br i1 %found, label %query, label %release
query:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 2
  %time = load float, ptr %tp, align 4
  %normal_z = load float, ptr %np, align 4
  %time_ok = fcmp oeq float %time, 1.0
  %nz_ok = fcmp oeq float %normal_z, 1.0
  %prev = call float @lml_next_float_down(float 1.0)
  %before = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float %prev)
  %outside = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %off, %struct.Vec3f %rd, float 1.0)
  %misses = or i32 %before, %outside
  %endpoints = icmp eq i32 %misses, 0
  %oblique = call i1 @check_ray(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 1.0, i32 0)
  %side = call i1 @check_ray(ptr %tree, %struct.Vec3f %off, %struct.Vec3f %rd, float 1.0, i32 -1)
  %axial = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 2.0, i32 0)
  %a0 = and i1 %area_ok, %pdf_ok
  %a1 = and i1 %a0, %n_ok
  %a2 = and i1 %a1, %time_ok
  %a3 = and i1 %a2, %nz_ok
  %a4 = and i1 %a3, %endpoints
  %a5 = and i1 %a4, %oblique
  %a6 = and i1 %a5, %side
  %a7 = and i1 %a6, %axial
  %passed = zext i1 %a7 to i32
  br label %release
release:
  %rc = phi i32 [ 0, %sample ], [ %passed, %query ]
  call void @pbrt_bvh_free(ptr %tree)
  ret i32 %rc
}

; Force the central two candidates into different subtrees, or pack all
; coincident faces into a single binary leaf spanning multiple packets.
define internal i32 @many(i32 %count, i1 %same) nounwind {
entry:
  %points = alloca [384 x %struct.Vec3f], align 16
  %idx = alloca [384 x i32], align 8
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %tree = alloca %struct.PbrtBVH, align 16
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %inc, %loop ]
  %odd = trunc i32 %i to i1
  %pair = lshr i32 %i, 1
  %spacing = shl i32 %pair, 2
  %offset = add i32 %spacing, 1
  %negative = sub i32 0, %offset
  %center = select i1 %odd, i32 %offset, i32 %negative
  %value = select i1 %same, i32 0, i32 %center
  %x = sitofp i32 %value to float
  %first = icmp ult i32 %i, 2
  %top = select i1 %first, float 0.0, float %x
  %left = fsub float %x, 2.0
  %right = fadd float %x, 2.0
  %a = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 4.0 }, float %left, 0
  %b = insertvalue %struct.Vec3f { float 0.0, float -1.0, float 4.0 }, float %right, 0
  %c = insertvalue %struct.Vec3f { float 0.0, float 2.0, float 4.0 }, float %top, 0
  %ia = mul i32 %i, 3
  %ib = add i32 %ia, 1
  %ic = add i32 %ia, 2
  %ap = getelementptr %struct.Vec3f, ptr %points, i32 %ia
  %bp = getelementptr %struct.Vec3f, ptr %points, i32 %ib
  %cp = getelementptr %struct.Vec3f, ptr %points, i32 %ic
  store %struct.Vec3f %a, ptr %ap, align 4
  store %struct.Vec3f %b, ptr %bp, align 4
  store %struct.Vec3f %c, ptr %cp, align 4
  %iap = getelementptr i32, ptr %idx, i32 %ia
  %ibp = getelementptr i32, ptr %idx, i32 %ib
  %icp = getelementptr i32, ptr %idx, i32 %ic
  store i32 %ia, ptr %iap, align 4
  store i32 %ib, ptr %ibp, align 4
  store i32 %ic, ptr %icp, align 4
  %inc = add i32 %i, 1
  %done = icmp eq i32 %inc, %count
  br i1 %done, label %build, label %loop
build:
  %vertices = mul i32 %count, 3
  %template = load %struct.PbrtTriMesh, ptr @slab, align 8
  %m0 = insertvalue %struct.PbrtTriMesh %template, i32 %vertices, 0
  %m1 = insertvalue %struct.PbrtTriMesh %m0, i32 %count, 1
  %m2 = insertvalue %struct.PbrtTriMesh %m1, ptr %points, 2
  %m = insertvalue %struct.PbrtTriMesh %m2, ptr %idx, 5
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  %built = call i32 @pbrt_bvh_build(ptr %tree, ptr %mesh, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  ret i32 0
query:
  %last = sub i32 %count, 1
  %l = select i1 %same, i32 %last, i32 0
  %r = select i1 %same, i32 %last, i32 1
  %l_ok = call i1 @check_ray(ptr %tree, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, %struct.Vec3f { float 0.25, float 0.0, float 1.0 }, float 4.0, i32 %l)
  %r_ok = call i1 @check_ray(ptr %tree, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, %struct.Vec3f { float -0.25, float 0.0, float 1.0 }, float 4.0, i32 %r)
  call void @pbrt_bvh_free(ptr %tree)
  %both = and i1 %l_ok, %r_ok
  %result = zext i1 %both to i32
  ret i32 %result
}

@oblique_small_name = private unnamed_addr constant [27 x i8] c"intersection/oblique_small\00"
@oblique_large_name = private unnamed_addr constant [27 x i8] c"intersection/oblique_large\00"
@wide_order_name = private unnamed_addr constant [24 x i8] c"intersection/wide_order\00"
@shared_leaf_name = private unnamed_addr constant [25 x i8] c"intersection/shared_leaf\00"

@tiny_direction_name = private unnamed_addr constant [28 x i8] c"intersection/tiny_direction\00"
@partition_serial_name = private unnamed_addr constant [30 x i8] c"intersection/partition_serial\00"
@partition_parallel_name = private unnamed_addr constant [32 x i8] c"intersection/partition_parallel\00"

; Tiny nonzero directions may have a vanishing squared magnitude.
define internal i32 @tiny_direction() nounwind {
entry:
  %points = alloca [3 x %struct.Vec3f], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %tree = alloca %struct.PbrtBVH, align 16
  %d = call float @pbrt_cpu_ldexpf(float 1.0, i32 -80)
  %h = fadd float %d, %d
  %a = insertvalue %struct.Vec3f { float -1.0, float -1.0, float 0.0 }, float %h, 2
  %b = insertvalue %struct.Vec3f { float 1.0, float -1.0, float 0.0 }, float %h, 2
  %c = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, float %h, 2
  %bp = getelementptr %struct.Vec3f, ptr %points, i32 1
  %cp = getelementptr %struct.Vec3f, ptr %points, i32 2
  store %struct.Vec3f %a, ptr %points, align 4
  store %struct.Vec3f %b, ptr %bp, align 4
  store %struct.Vec3f %c, ptr %cp, align 4
  %template = load %struct.PbrtTriMesh, ptr @slab, align 8
  %m = insertvalue %struct.PbrtTriMesh %template, ptr %points, 2
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  %built = call i32 @pbrt_bvh_build(ptr %tree, ptr %mesh, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  ret i32 0
query:
  %rd = insertvalue %struct.Vec3f zeroinitializer, float %d, 2
  %hit = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float 2.0, i32 0)
  %zero = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float 2.0, i32 -1)
  call void @pbrt_bvh_free(ptr %tree)
  %both = and i1 %hit, %zero
  %result = zext i1 %both to i32
  ret i32 %result
}

declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
@partition_points = private constant [18 x float] [
  float -1.0, float -1.0, float 4.0,
  float 1.0, float -1.0, float 4.0,
  float 0.0, float 1.0, float 4.0,
  float 9.0, float -1.0, float 4.0,
  float 11.0, float -1.0, float 4.0,
  float 10.0, float 1.0, float 4.0
], align 8

; Serial Hoare swaps the first and last triangle. The resulting right-hand
; leaf holds 65537 faces. Traversing in either direction ends on face zero.
define internal i32 @partition(i32 %workers, i32 %policy) nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %tree = alloca %struct.PbrtBVH, align 16
  %ind = call ptr @lml_alloc(i64 786468)
  %valid = icmp ne ptr %ind, null
  br i1 %valid, label %fill, label %fail
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %one = icmp eq i32 %i, 1
  %last = icmp eq i32 %i, 65538
  %first = or i1 %one, %last
  %v = select i1 %first, i32 0, i32 3
  %v1 = add i32 %v, 1
  %v2 = add i32 %v, 2
  %at = getelementptr [3 x i32], ptr %ind, i32 %i
  %at1 = getelementptr i32, ptr %at, i32 1
  %at2 = getelementptr i32, ptr %at, i32 2
  store i32 %v, ptr %at, align 4
  store i32 %v1, ptr %at1, align 4
  store i32 %v2, ptr %at2, align 4
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 65539
  br i1 %more, label %fill, label %build
build:
  %m = insertvalue %struct.PbrtTriMesh { i32 6, i32 65539, ptr @partition_points, ptr null, ptr null, ptr null, i32 7, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %ind, 5
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  call void @lml_parallel_init(i32 %workers)
  %built = call i32 @pbrt_bvh_build_config(ptr %tree, ptr %mesh, i32 1, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr null, i32 %policy, ptr null)
  call void @lml_parallel_cleanup()
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  call void @lml_free(ptr %ind)
  ret i32 0
query:
  ; Hoare ordering ends in faces 1 and 0, stable Morton in 65538 and 65537.
  %hlbvh = icmp eq i32 %policy, -3
  %left = select i1 %hlbvh, i32 65538, i32 1
  %right = select i1 %hlbvh, i32 65537, i32 0
  %a = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0, i32 %left)
  %b = call i1 @check_ray(ptr %tree, %struct.Vec3f { float 10.0, float 0.0, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0, i32 %right)
  %c = call i1 @check_ray(ptr %tree, %struct.Vec3f { float 11.0, float 0.0, float 0.0 }, %struct.Vec3f { float -0.25, float 0.0, float 1.0 }, float 4.0, i32 %right)
  call void @pbrt_bvh_free(ptr %tree)
  call void @lml_free(ptr %ind)
  %both = and i1 %a, %b
  %all = and i1 %both, %c
  %result = zext i1 %all to i32
  ret i32 %result
}

%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}

declare i32 @test_write_scene(ptr, ptr)
declare void @pbrt_colorspace_init_builtins()
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)

; The first two triangles share the diagonal hit by the primary ray.
; Off-axis faces force a median selection or a sort of 18 kd events.
; Finalize both scene paths without starting either integrator.
@edge_path = private unnamed_addr constant [26 x i8] c"build/test_edge_ties.pbrt\00"
@default_face_name = private unnamed_addr constant [26 x i8] c"intersection/default_face\00"
@default_face_src = private unnamed_addr constant [306 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22middle\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11]\0A\00"
@incomplete_faces_name = private unnamed_addr constant [30 x i8] c"intersection/incomplete_faces\00"
@incomplete_faces_src = private unnamed_addr constant [333 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22middle\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11] \22integer faceIndices\22 [17]\0A\00"
@edge_equal_name = private unnamed_addr constant [24 x i8] c"intersection/edge_equal\00"
@edge_equal_src = private unnamed_addr constant [341 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22equal\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11] \22integer faceIndices\22 [17 18 19 20]\0A\00"
@edge_middle_name = private unnamed_addr constant [25 x i8] c"intersection/edge_middle\00"
@edge_middle_src = private unnamed_addr constant [342 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22middle\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11] \22integer faceIndices\22 [17 18 19 20]\0A\00"
@edge_kd_name = private unnamed_addr constant [21 x i8] c"intersection/edge_kd\00"
@edge_kd_src = private unnamed_addr constant [474 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22kdtree\22 \22integer maxprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4 5 -1 4 7 -1 4 6 1 4 6 -1 4 8 -1 4 7 1 4 7 -1 4 9 -1 4 8 1 4 8 -1 4 10 -1 4 9 1 4 9 -1 4 11 -1 4 10 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26] \22integer faceIndices\22 [17 18 19 20 21 22 23 24 25]\0A\00"
@edge_kd_leaf_name = private unnamed_addr constant [26 x i8] c"intersection/edge_kd_leaf\00"
@edge_kd_leaf_src = private unnamed_addr constant [474 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22kdtree\22 \22integer maxprims\22 9\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4 5 -1 4 7 -1 4 6 1 4 6 -1 4 8 -1 4 7 1 4 7 -1 4 9 -1 4 8 1 4 8 -1 4 10 -1 4 9 1 4 9 -1 4 11 -1 4 10 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26] \22integer faceIndices\22 [17 18 19 20 21 22 23 24 25]\0A\00"

@triangle_first_name = private unnamed_addr constant [28 x i8] c"intersection/triangle_first\00"
@triangle_first_src = private unnamed_addr constant [523 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AMakeNamedMaterial \22red\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [1 0 0]\0AMakeNamedMaterial \22green\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [0 1 0]\0AAttributeBegin\0ANamedMaterial \22red\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2]\0AAttributeEnd\0AAttributeBegin\0ANamedMaterial \22green\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\0AAttributeEnd\0A\00"
@curve_first_name = private unnamed_addr constant [25 x i8] c"intersection/curve_first\00"
@curve_first_src = private unnamed_addr constant [523 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AMakeNamedMaterial \22red\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [1 0 0]\0AMakeNamedMaterial \22green\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [0 1 0]\0AAttributeBegin\0ANamedMaterial \22green\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\0AAttributeEnd\0AAttributeBegin\0ANamedMaterial \22red\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2]\0AAttributeEnd\0A\00"
@instance_order_name = private unnamed_addr constant [28 x i8] c"intersection/instance_order\00"
@instance_order_src = private unnamed_addr constant [574 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AMakeNamedMaterial \22red\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [1 0 0]\0AMakeNamedMaterial \22green\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [0 1 0]\0AObjectBegin \22pair\22\0AAttributeBegin\0ANamedMaterial \22green\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\0AAttributeEnd\0AAttributeBegin\0ANamedMaterial \22red\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2]\0AAttributeEnd\0AObjectEnd\0AObjectInstance \22pair\22\0A\00"
@disk_first_name = private unnamed_addr constant [24 x i8] c"intersection/disk_first\00"
@disk_first_src = private unnamed_addr constant [446 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AMakeNamedMaterial \22red\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [1 0 0]\0AMakeNamedMaterial \22green\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [0 1 0]\0AAttributeBegin\0ANamedMaterial \22green\22\0ATranslate 0 0 2\0AShape \22disk\22 \22float radius\22 1\0AAttributeEnd\0AAttributeBegin\0ANamedMaterial \22red\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2]\0AAttributeEnd\0A\00"
@disk_last_name = private unnamed_addr constant [23 x i8] c"intersection/disk_last\00"
@disk_last_src = private unnamed_addr constant [446 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AMakeNamedMaterial \22red\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [1 0 0]\0AMakeNamedMaterial \22green\22 \22string type\22 \22diffuse\22 \22rgb reflectance\22 [0 1 0]\0AAttributeBegin\0ANamedMaterial \22red\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2]\0AAttributeEnd\0AAttributeBegin\0ANamedMaterial \22green\22\0ATranslate 0 0 2\0AShape \22disk\22 \22float radius\22 1\0AAttributeEnd\0A\00"

define internal i32 @edge_scene(ptr %source, i32 %face) nounwind {
entry:
  %ok = call i32 @fixture_scene(ptr %source, i32 %face, i32 -1)
  ret i32 %ok
}

define internal i32 @fixture_scene(ptr %source, i32 %face, i32 %owner) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %w = call i32 @test_write_scene(ptr @edge_path, ptr %source)
  %written = icmp ne i32 %w, 0
  br i1 %written, label %parse, label %done
parse:
  %parsed = call i32 @pbrt_parse_scene_file(ptr @edge_path, ptr %sc)
  %good = icmp ne i32 %parsed, 0
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %wave_slot = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  br i1 %good, label %build, label %done
build:
  %wave = phi i32 [ 0, %parse ], [ 1, %query ]
  store i32 %wave, ptr %wave_slot, align 4
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %built, 0
  br i1 %ready, label %check, label %done
check:
  %by_face = icmp slt i32 %owner, 0
  br i1 %by_face, label %face_check, label %owner_check
face_check:
  %edge = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0, i32 %face)
  br label %query
owner_check:
  %owner_hit = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 100.0, ptr %si)
  %found = icmp ne i32 %owner_hit, 0
  br i1 %found, label %verify_owner, label %query
verify_owner:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %mp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %t = load float, ptr %tp, align 4
  %id = load i32, ptr %mp, align 4
  %same_t = fcmp oeq float %t, 2.0
  %same_id = icmp eq i32 %id, %owner
  %matches = and i1 %same_t, %same_id
  br label %query
query:
  %hit = phi i1 [ %edge, %face_check ], [ false, %owner_check ], [ %matches, %verify_owner ]
  %cpu = icmp eq i32 %wave, 0
  %again = and i1 %hit, %cpu
  br i1 %again, label %build, label %done
done:
  %ok = phi i1 [ false, %entry ], [ false, %parse ], [ false, %build ], [ %hit, %query ]
  call void @pbrt_scene_free(ptr %sc)
  %result = zext i1 %ok to i32
  ret i32 %result
}

%struct.PbrtInstance = type { ptr, %struct.Transform, i32, ptr }

declare void @pbrt_xform_scale(float, float, float, ptr)
declare i32 @pbrt_bvh_build_config(ptr, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr)

; The world-space hit remains two units away when the local ray's
; squared length becomes subnormal, zero or infinite.
define internal i1 @scaled_instance(i32 %power, i32 %policy) nounwind {
entry:
  %points = alloca [3 x %struct.Vec3f], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %proto = alloca %struct.PbrtBVH, align 16
  %tree = alloca %struct.PbrtBVH, align 16
  %instance = alloca %struct.PbrtInstance, align 32
  %si = alloca %struct.SurfaceInteraction, align 16
  %h_exp = sub i32 1, %power
  %scale = call float @pbrt_cpu_ldexpf(float 1.0, i32 %power)
  %h = call float @pbrt_cpu_ldexpf(float 1.0, i32 %h_exp)
  %a = insertvalue %struct.Vec3f { float -1.0, float -1.0, float 0.0 }, float %h, 2
  %b = insertvalue %struct.Vec3f { float 1.0, float -1.0, float 0.0 }, float %h, 2
  %c = insertvalue %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, float %h, 2
  %bp = getelementptr %struct.Vec3f, ptr %points, i32 1
  %cp = getelementptr %struct.Vec3f, ptr %points, i32 2
  store %struct.Vec3f %a, ptr %points, align 4
  store %struct.Vec3f %b, ptr %bp, align 4
  store %struct.Vec3f %c, ptr %cp, align 4
  %template = load %struct.PbrtTriMesh, ptr @slab, align 8
  %m = insertvalue %struct.PbrtTriMesh %template, ptr %points, 2
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  %built = call i32 @pbrt_bvh_build(ptr %proto, ptr %mesh, i32 1)
  %success = icmp ne i32 %built, 0
  br i1 %success, label %build, label %fail
fail:
  ret i1 false
build:
  %motion_ptr = getelementptr %struct.PbrtInstance, ptr %instance, i64 0, i32 3
  store ptr null, ptr %motion_ptr, align 8
  %xf = getelementptr %struct.PbrtInstance, ptr %instance, i64 0, i32 1
  %swaps = getelementptr %struct.PbrtInstance, ptr %instance, i64 0, i32 2
  store ptr %proto, ptr %instance, align 8
  store i32 0, ptr %swaps, align 4
  call void @pbrt_xform_scale(float 1.0, float 1.0, float %scale, ptr %xf)
  %ready = call i32 @pbrt_bvh_build_config(ptr %tree, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %instance, i32 1, ptr null, i32 %policy, ptr null)
  %complete = icmp ne i32 %ready, 0
  br i1 %complete, label %query, label %done
query:
  %rd = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %checked = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float 2.0, i32 0)
  %hit = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, float 4.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  %valid = and i1 %checked, %found
  br i1 %valid, label %inspect, label %release
inspect:
  %pp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0, i32 2
  %wp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2, i32 2
  %gp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 2
  %sp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4, i32 2
  %pos = load float, ptr %pp, align 4
  %wo = load float, ptr %wp, align 4
  %gn = load float, ptr %gp, align 4
  %sn = load float, ptr %sp, align 4
  %p_ok = fcmp oeq float %pos, 2.0
  %w_ok = fcmp oeq float %wo, -1.0
  %g_ok = fcmp oeq float %gn, 1.0
  %s_ok = fcmp oeq float %sn, 1.0
  %pw = and i1 %p_ok, %w_ok
  %gs = and i1 %g_ok, %s_ok
  %pass = and i1 %pw, %gs
  br label %release
release:
  %ok = phi i1 [ false, %query ], [ %pass, %inspect ]
  call void @pbrt_bvh_free(ptr %tree)
  br label %done
done:
  %passed = phi i1 [ false, %build ], [ %ok, %release ]
  call void @pbrt_bvh_free(ptr %proto)
  ret i1 %passed
}

define internal i32 @scaled_instances(i32 %policy) nounwind {
entry:
  %a = call i1 @scaled_instance(i32 74, i32 %policy)
  %b = call i1 @scaled_instance(i32 75, i32 %policy)
  %c = call i1 @scaled_instance(i32 80, i32 %policy)
  %d = call i1 @scaled_instance(i32 -80, i32 %policy)
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ok = and i1 %ab, %cd
  %result = zext i1 %ok to i32
  ret i32 %result
}

@bvh_scaled_name = private unnamed_addr constant [33 x i8] c"intersection/bvh_scaled_instance\00"
@hlbvh_scaled_name = private unnamed_addr constant [35 x i8] c"intersection/hlbvh_scaled_instance\00"
@kd_scaled_name = private unnamed_addr constant [32 x i8] c"intersection/kd_scaled_instance\00"

; Object placement and alpha cutouts must also work without the SAH builder.
@implicit_name = private unnamed_addr constant [31 x i8] c"intersection/implicit_triangle\00"
@implicit_src = private unnamed_addr constant [126 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-6 -3 4 0 3 4 6 -3 4]\0A\00"
@bvh_instance_name = private unnamed_addr constant [26 x i8] c"intersection/bvh_instance\00"
@bvh_instance_src = private unnamed_addr constant [292 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22\0AWorldBegin\0AObjectBegin \22target\22\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 1 1 -1 1 0 1 1] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [73]\0AObjectEnd\0AAttributeBegin\0AScale 1 1 4\0AObjectInstance \22target\22\0AAttributeEnd\0A\00"
@bvh_alpha_name = private unnamed_addr constant [23 x i8] c"intersection/bvh_alpha\00"
@bvh_alpha_src = private unnamed_addr constant [267 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2] \22integer indices\22 [0 1 2] \22float alpha\22 0\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4] \22integer indices\22 [0 1 2]\0A\00"
@hlbvh_instance_name = private unnamed_addr constant [28 x i8] c"intersection/hlbvh_instance\00"
@hlbvh_instance_src = private unnamed_addr constant [321 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22\0AWorldBegin\0AObjectBegin \22target\22\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 1 1 -1 1 0 1 1] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [73]\0AObjectEnd\0AAttributeBegin\0AScale 1 1 4\0AObjectInstance \22target\22\0AAttributeEnd\0A\00"
@hlbvh_alpha_name = private unnamed_addr constant [25 x i8] c"intersection/hlbvh_alpha\00"
@hlbvh_alpha_src = private unnamed_addr constant [296 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2] \22integer indices\22 [0 1 2] \22float alpha\22 0\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4] \22integer indices\22 [0 1 2]\0A\00"
@kdtree_instance_name = private unnamed_addr constant [29 x i8] c"intersection/kdtree_instance\00"
@kdtree_instance_src = private unnamed_addr constant [295 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22kdtree\22\0AWorldBegin\0AObjectBegin \22target\22\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 1 1 -1 1 0 1 1] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [73]\0AObjectEnd\0AAttributeBegin\0AScale 1 1 4\0AObjectInstance \22target\22\0AAttributeEnd\0A\00"
@kdtree_alpha_name = private unnamed_addr constant [26 x i8] c"intersection/kdtree_alpha\00"
@kdtree_alpha_src = private unnamed_addr constant [270 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22kdtree\22\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 2 1 -1 2 0 1 2] \22integer indices\22 [0 1 2] \22float alpha\22 0\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4] \22integer indices\22 [0 1 2]\0A\00"

; The root span, and the sum of the two positive endpoint coordinates,
; overflow even though each center is representable. Keep all three cells.
%struct.BVHBuildPrim = type { <4 x float>, <4 x float> }
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
declare i32 @pbrt_build_hlbvh(ptr, i32, ptr, ptr, ptr)
@hlbvh_wide_name = private unnamed_addr constant [24 x i8] c"intersection/hlbvh_wide\00"

define internal i32 @hlbvh_wide() nounwind {
entry:
  %prims = alloca [3 x %struct.BVHBuildPrim], align 32
  %nodes = alloca [5 x %struct.LinearBVHNode], align 16
  %ordered = alloca [3 x { i32, i32 }], align 8
  %max = call float @lml_next_float_down(float f0x7F800000)
  %high = fmul float %max, 0.875
  %middle = fmul float %max, 0.625
  %low = fneg float %high
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %first = icmp eq i32 %i, 0
  %second = icmp eq i32 %i, 1
  %other = select i1 %second, float %low, float %middle
  %x = select i1 %first, float %high, float %other
  %lo = insertelement <4 x float> <float 0.0, float -1.0, float -1.0, float 0.0>, float %x, i32 0
  %hi = insertelement <4 x float> <float 0.0, float 1.0, float 1.0, float 0.0>, float %x, i32 0
  %a = getelementptr %struct.BVHBuildPrim, ptr %prims, i32 %i, i32 0
  %b = getelementptr %struct.BVHBuildPrim, ptr %prims, i32 %i, i32 1
  store <4 x float> %lo, ptr %a, align 16
  store <4 x float> %hi, ptr %b, align 16
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %fill, label %build
build:
  %count = call i32 @pbrt_build_hlbvh(ptr %prims, i32 3, ptr %nodes, ptr %ordered, ptr null)
  %full = icmp eq i32 %count, 5
  br i1 %full, label %check, label %fail
check:
  %rootp = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 0, i32 3
  %rightp = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 2, i32 3
  %root = load i8, ptr %rootp, align 1
  %right = load i8, ptr %rightp, align 1
  %axis = or i8 %root, %right
  %both_x = icmp eq i8 %axis, 0
  %leafp = getelementptr %struct.LinearBVHNode, ptr %nodes, i32 3
  %leaf = load float, ptr %leafp, align 4
  %ordered_x = fcmp oeq float %leaf, %middle
  %ok = and i1 %both_x, %ordered_x
  %ret = zext i1 %ok to i32
  ret i32 %ret
fail:
  ret i32 0
}

; Two same-cell faces must remain together. Distinct treelets use upper SAH
; (x here), even when the high Morton bit orders them by y and the cap is 255.
@instance_parameter_name = private unnamed_addr constant [32 x i8] c"intersection/instance_parameter\00"
@instance_parameter_src = private unnamed_addr constant [245 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AObjectBegin \22item\22\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -2 8388612 2 -2 8388612 0 2 8388612] \22integer faceIndices\22 [17]\0AObjectEnd\0ATranslate 0 0 -8388608\0AObjectInstance \22item\22\0A\00"
@animated_edge_name = private unnamed_addr constant [27 x i8] c"intersection/animated_edge\00"
@animated_edge_src = private unnamed_addr constant [348 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AObjectBegin \22item\22\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -2 8388612 2 -2 8388612 0 2 8388612] \22integer faceIndices\22 [17]\0AObjectEnd\0ATranslate 0 0 -8388608\0AActiveTransform StartTime Translate -1 0 0 ActiveTransform EndTime Translate 1 0 0 ActiveTransform All\0AObjectInstance \22item\22\0A\00"
@instance_behind_name = private unnamed_addr constant [29 x i8] c"intersection/instance_behind\00"
@instance_behind_src = private unnamed_addr constant [327 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -2 4 2 -2 4 0 2 4] \22integer faceIndices\22 [31]\0AObjectBegin \22item\22\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -2 8388613 2 -2 8388613 0 2 8388613] \22integer faceIndices\22 [17]\0AObjectEnd\0ATranslate 0 0 -8388608\0AObjectInstance \22item\22\0A\00"
@curve_parameter_name = private unnamed_addr constant [29 x i8] c"intersection/curve_parameter\00"
@curve_parameter_src = private unnamed_addr constant [296 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AObjectBegin \22strand\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 1048580 0 -0.5 1048580 0 0.5 1048580 0 1.5 1048580]\0AObjectEnd\0ATranslate 0 0 -1048576\0AObjectInstance \22strand\22\0A\00"
@curve_close_name = private unnamed_addr constant [25 x i8] c"intersection/curve_close\00"
@curve_close_src = private unnamed_addr constant [296 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AObjectBegin \22strand\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 8388612 0 -0.5 8388612 0 0.5 8388612 0 1.5 8388612]\0AObjectEnd\0ATranslate 0 0 -8388608\0AObjectInstance \22strand\22\0A\00"
@curve_motion_close_name = private unnamed_addr constant [32 x i8] c"intersection/curve_motion_close\00"
@curve_motion_close_src = private unnamed_addr constant [361 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0AObjectBegin \22strand\22\0AShape \22curve\22 \22string type\22 \22flat\22 \22integer splitdepth\22 0 \22float width\22 0.5 \22point3 P\22 [0 -1.5 16777220 0 -0.5 16777220 0 0.5 16777220 0 1.5 16777220]\0AObjectEnd\0ATranslate 0 0 -16777216\0AActiveTransform EndTime Translate 1 0 0 ActiveTransform All\0AObjectInstance \22strand\22\0A\00"
@sah_world_order_name = private unnamed_addr constant [29 x i8] c"intersection/sah_world_order\00"
@sah_world_order_src = private unnamed_addr constant [330 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22sah\22 \22integer maxnodeprims\22 255\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8] \22integer faceIndices\22 [31 41 51]\0A\00"
@sah_prototype_order_name = private unnamed_addr constant [33 x i8] c"intersection/sah_prototype_order\00"
@sah_prototype_order_src = private unnamed_addr constant [381 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22sah\22 \22integer maxnodeprims\22 255\0AWorldBegin\0AObjectBegin \22item\22\0AShape \22trianglemesh\22 \22point3 P\22 [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8] \22integer faceIndices\22 [31 41 51]\0AObjectEnd\0AObjectInstance \22item\22\0A\00"
@sah_animated_order_name = private unnamed_addr constant [32 x i8] c"intersection/sah_animated_order\00"
@sah_animated_order_src = private unnamed_addr constant [390 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22sah\22 \22integer maxnodeprims\22 255\0AWorldBegin\0AActiveTransform EndTime Translate 1 0 0 ActiveTransform All\0AShape \22trianglemesh\22 \22point3 P\22 [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8] \22integer faceIndices\22 [31 41 51]\0A\00"
@hlbvh_cell_name = private unnamed_addr constant [24 x i8] c"intersection/hlbvh_cell\00"
@hlbvh_cell_src = private unnamed_addr constant [328 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4 -0.75 -1 4 1.25 -1 4 0.25 1 4 2047 -1 4 2049 -1 4 2048 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8] \22integer faceIndices\22 [31 41 51]\0A\00"
@hlbvh_mesh_order_name = private unnamed_addr constant [30 x i8] c"intersection/hlbvh_mesh_order\00"
@hlbvh_mesh_order_src = private unnamed_addr constant [484 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [31]\0AShape \22trianglemesh\22 \22point3 P\22 [-0.75 -1 4 1.25 -1 4 0.25 1 4] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [41]\0AShape \22trianglemesh\22 \22point3 P\22 [2047 -1 4 2049 -1 4 2048 1 4] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [51]\0A\00"
@sah_cell_name = private unnamed_addr constant [22 x i8] c"intersection/sah_cell\00"
@sah_cell_src = private unnamed_addr constant [326 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22sah\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1 4 1 -1 4 0 1 4 -0.75 -1 4 1.25 -1 4 0.25 1 4 2047 -1 4 2049 -1 4 2048 1 4] \22integer indices\22 [0 1 2 3 4 5 6 7 8] \22integer faceIndices\22 [31 41 51]\0A\00"
@hlbvh_upper_sah_name = private unnamed_addr constant [29 x i8] c"intersection/hlbvh_upper_sah\00"
@hlbvh_upper_sah_src = private unnamed_addr constant [292 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22 \22integer maxnodeprims\22 1\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -1 4 1 -1 4 -0.5 1.5 4 -1 -1.5 4 2 -1.5 4 0.5 1 4] \22integer indices\22 [0 1 2 3 4 5] \22integer faceIndices\22 [31 41]\0A\00"
@hlbvh_treelet_cap_name = private unnamed_addr constant [31 x i8] c"intersection/hlbvh_treelet_cap\00"
@hlbvh_treelet_cap_src = private unnamed_addr constant [372 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AAccelerator \22bvh\22 \22string splitmethod\22 \22hlbvh\22 \22integer maxnodeprims\22 255\0AWorldBegin\0AShape \22trianglemesh\22 \22point3 P\22 [-2 -1 4 1 -1 4 -0.5 1.5 4] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [31]\0AShape \22trianglemesh\22 \22point3 P\22 [-1 -1.5 4 2 -1.5 4 0.5 1 4] \22integer indices\22 [0 1 2] \22integer faceIndices\22 [41]\0A\00"
@hlbvh_serial_name = private unnamed_addr constant [26 x i8] c"intersection/hlbvh_serial\00"
@hlbvh_parallel_name = private unnamed_addr constant [28 x i8] c"intersection/hlbvh_parallel\00"

define void @test_intersection() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  ; Equal hits inside a leaf follow declaration order. Disk alone excludes tMax.
  %triangle_first = call i32 @fixture_scene(ptr @triangle_first_src, i32 0, i32 2)
  call void @lml_test_record(ptr @triangle_first_name, i32 %triangle_first)
  %curve_first = call i32 @fixture_scene(ptr @curve_first_src, i32 0, i32 1)
  call void @lml_test_record(ptr @curve_first_name, i32 %curve_first)
  %instance_order = call i32 @fixture_scene(ptr @instance_order_src, i32 0, i32 1)
  call void @lml_test_record(ptr @instance_order_name, i32 %instance_order)
  %disk_first = call i32 @fixture_scene(ptr @disk_first_src, i32 0, i32 1)
  call void @lml_test_record(ptr @disk_first_name, i32 %disk_first)
  %disk_last = call i32 @fixture_scene(ptr @disk_last_src, i32 0, i32 1)
  call void @lml_test_record(ptr @disk_last_name, i32 %disk_last)
  %bvh_scaled = call i32 @scaled_instances(i32 4)
  call void @lml_test_record(ptr @bvh_scaled_name, i32 %bvh_scaled)
  %hlbvh_scaled = call i32 @scaled_instances(i32 -3)
  call void @lml_test_record(ptr @hlbvh_scaled_name, i32 %hlbvh_scaled)
  %kd_scaled = call i32 @scaled_instances(i32 -4)
  call void @lml_test_record(ptr @kd_scaled_name, i32 %kd_scaled)
  %implicit = call i32 @edge_scene(ptr @implicit_src, i32 0)
  call void @lml_test_record(ptr @implicit_name, i32 %implicit)
  %bvh_instance = call i32 @edge_scene(ptr @bvh_instance_src, i32 73)
  call void @lml_test_record(ptr @bvh_instance_name, i32 %bvh_instance)
  %bvh_alpha = call i32 @edge_scene(ptr @bvh_alpha_src, i32 0)
  call void @lml_test_record(ptr @bvh_alpha_name, i32 %bvh_alpha)
  %hlbvh_instance = call i32 @edge_scene(ptr @hlbvh_instance_src, i32 73)
  call void @lml_test_record(ptr @hlbvh_instance_name, i32 %hlbvh_instance)
  %hlbvh_alpha = call i32 @edge_scene(ptr @hlbvh_alpha_src, i32 0)
  call void @lml_test_record(ptr @hlbvh_alpha_name, i32 %hlbvh_alpha)
  %kdtree_instance = call i32 @edge_scene(ptr @kdtree_instance_src, i32 73)
  call void @lml_test_record(ptr @kdtree_instance_name, i32 %kdtree_instance)
  %kdtree_alpha = call i32 @edge_scene(ptr @kdtree_alpha_src, i32 0)
  call void @lml_test_record(ptr @kdtree_alpha_name, i32 %kdtree_alpha)
  %default_face = call i32 @edge_scene(ptr @default_face_src, i32 0)
  call void @lml_test_record(ptr @default_face_name, i32 %default_face)
  %incomplete_faces = call i32 @edge_scene(ptr @incomplete_faces_src, i32 0)
  call void @lml_test_record(ptr @incomplete_faces_name, i32 %incomplete_faces)
  %equal = call i32 @edge_scene(ptr @edge_equal_src, i32 17)
  call void @lml_test_record(ptr @edge_equal_name, i32 %equal)
  %middle = call i32 @edge_scene(ptr @edge_middle_src, i32 18)
  call void @lml_test_record(ptr @edge_middle_name, i32 %middle)
  %kd = call i32 @edge_scene(ptr @edge_kd_src, i32 17)
  call void @lml_test_record(ptr @edge_kd_name, i32 %kd)
  %kd_leaf = call i32 @edge_scene(ptr @edge_kd_leaf_src, i32 18)
  call void @lml_test_record(ptr @edge_kd_leaf_name, i32 %kd_leaf)
  %tiny = call i32 @tiny_direction()
  call void @lml_test_record(ptr @tiny_direction_name, i32 %tiny)
  %wide_h = call i32 @hlbvh_wide()
  call void @lml_test_record(ptr @hlbvh_wide_name, i32 %wide_h)
  %instance_parameter = call i32 @edge_scene(ptr @instance_parameter_src, i32 17)
  call void @lml_test_record(ptr @instance_parameter_name, i32 %instance_parameter)
  %animated_edge = call i32 @edge_scene(ptr @animated_edge_src, i32 17)
  call void @lml_test_record(ptr @animated_edge_name, i32 %animated_edge)
  %instance_behind = call i32 @edge_scene(ptr @instance_behind_src, i32 31)
  call void @lml_test_record(ptr @instance_behind_name, i32 %instance_behind)
  %curve_parameter = call i32 @edge_scene(ptr @curve_parameter_src, i32 0)
  call void @lml_test_record(ptr @curve_parameter_name, i32 %curve_parameter)
  %curve_close = call i32 @edge_scene(ptr @curve_close_src, i32 0)
  call void @lml_test_record(ptr @curve_close_name, i32 %curve_close)
  %curve_motion_close = call i32 @edge_scene(ptr @curve_motion_close_src, i32 0)
  call void @lml_test_record(ptr @curve_motion_close_name, i32 %curve_motion_close)
  %sah_world_order = call i32 @edge_scene(ptr @sah_world_order_src, i32 51)
  call void @lml_test_record(ptr @sah_world_order_name, i32 %sah_world_order)
  %sah_prototype_order = call i32 @edge_scene(ptr @sah_prototype_order_src, i32 31)
  call void @lml_test_record(ptr @sah_prototype_order_name, i32 %sah_prototype_order)
  %sah_animated_order = call i32 @edge_scene(ptr @sah_animated_order_src, i32 31)
  call void @lml_test_record(ptr @sah_animated_order_name, i32 %sah_animated_order)
  %hlbvh_cell = call i32 @edge_scene(ptr @hlbvh_cell_src, i32 41)
  call void @lml_test_record(ptr @hlbvh_cell_name, i32 %hlbvh_cell)
  %hlbvh_mesh_order = call i32 @edge_scene(ptr @hlbvh_mesh_order_src, i32 41)
  call void @lml_test_record(ptr @hlbvh_mesh_order_name, i32 %hlbvh_mesh_order)
  %sah_cell = call i32 @edge_scene(ptr @sah_cell_src, i32 31)
  call void @lml_test_record(ptr @sah_cell_name, i32 %sah_cell)
  %hlbvh_upper_sah = call i32 @edge_scene(ptr @hlbvh_upper_sah_src, i32 31)
  call void @lml_test_record(ptr @hlbvh_upper_sah_name, i32 %hlbvh_upper_sah)
  %hlbvh_treelet_cap = call i32 @edge_scene(ptr @hlbvh_treelet_cap_src, i32 31)
  call void @lml_test_record(ptr @hlbvh_treelet_cap_name, i32 %hlbvh_treelet_cap)
  %hlbvh_serial = call i32 @partition(i32 1, i32 -3)
  call void @lml_test_record(ptr @hlbvh_serial_name, i32 %hlbvh_serial)
  %hlbvh_parallel = call i32 @partition(i32 4, i32 -3)
  call void @lml_test_record(ptr @hlbvh_parallel_name, i32 %hlbvh_parallel)
  %serial = call i32 @partition(i32 1, i32 4)
  call void @lml_test_record(ptr @partition_serial_name, i32 %serial)
  %par = call i32 @partition(i32 4, i32 4)
  call void @lml_test_record(ptr @partition_parallel_name, i32 %par)
  %small = call i32 @projected(i32 -40)
  call void @lml_test_record(ptr @oblique_small_name, i32 %small)
  %large = call i32 @projected(i32 40)
  call void @lml_test_record(ptr @oblique_large_name, i32 %large)
  %wide = call i32 @many(i32 16, i1 false)
  %deep = call i32 @many(i32 128, i1 false)
  %nodes = and i32 %wide, %deep
  call void @lml_test_record(ptr @wide_order_name, i32 %nodes)
  %few = call i32 @many(i32 5, i1 true)
  %many = call i32 @many(i32 17, i1 true)
  %leaf = and i32 %few, %many
  call void @lml_test_record(ptr @shared_leaf_name, i32 %leaf)
  %slabs = call i32 @check_slabs(i1 false)
  %kd_slabs = call i32 @check_slabs(i1 true)
  call void @lml_test_record(ptr @kd_slab_name, i32 %kd_slabs)
  %siblings = call i32 @kd_siblings()
  call void @lml_test_record(ptr @kd_siblings_name, i32 %siblings)
  call void @lml_test_record(ptr @slab_name, i32 %slabs)
  %flat = call i32 @check_tie(ptr @flat, i32 0, i32 1)
  call void @lml_test_record(ptr @flat_name, i32 %flat)
  %slope = call i32 @check_tie(ptr @slope, i32 1, i32 0)
  call void @lml_test_record(ptr @slope_name, i32 %slope)
  ret void
}
