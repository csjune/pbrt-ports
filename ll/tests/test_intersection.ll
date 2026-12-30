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
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }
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
@slab = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @slab_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1 }, align 8
@flat_name = private unnamed_addr constant [22 x i8] c"intersection/tie_flat\00"
@flat_points = private constant [18 x float] [
  float -3.0, float -1.0, float 4.0,
  float 1.0, float -1.0, float 4.0,
  float 0.0, float 2.0, float 4.0,
  float -1.0, float -1.0, float 4.0,
  float 3.0, float -1.0, float 4.0,
  float 0.0, float 2.0, float 4.0
], align 8
@flat = private constant %struct.PbrtTriMesh { i32 6, i32 2, ptr @flat_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1 }, align 8
@slope_name = private unnamed_addr constant [23 x i8] c"intersection/tie_slope\00"
@slope_points = private constant [18 x float] [
  float -3.0, float -1.0, float 2.5,
  float 1.0, float -1.0, float 4.5,
  float 0.0, float 2.0, float 4.0,
  float -1.0, float -1.0, float 3.5,
  float 3.0, float -1.0, float 5.5,
  float 0.0, float 2.0, float 4.0
], align 8
@slope = private constant %struct.PbrtTriMesh { i32 6, i32 2, ptr @slope_points, ptr null, ptr null, ptr @indices, i32 7, i32 -1, i32 0, i32 -1, i32 -1 }, align 8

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

define internal i32 @check_slabs() nounwind {
entry:
  %bvh = alloca %struct.PbrtBVH, align 16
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
define internal i32 @partition(i32 %workers) nounwind {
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
  %m = insertvalue %struct.PbrtTriMesh { i32 6, i32 65539, ptr @partition_points, ptr null, ptr null, ptr null, i32 7, i32 -1, i32 0, i32 -1, i32 -1 }, ptr %ind, 5
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8
  call void @lml_parallel_init(i32 %workers)
  %built = call i32 @pbrt_bvh_build(ptr %tree, ptr %mesh, i32 1)
  call void @lml_parallel_cleanup()
  %success = icmp ne i32 %built, 0
  br i1 %success, label %query, label %fail
fail:
  call void @lml_free(ptr %ind)
  ret i32 0
query:
  %a = call i1 @check_ray(ptr %tree, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0, i32 1)
  %b = call i1 @check_ray(ptr %tree, %struct.Vec3f { float 10.0, float 0.0, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 4.0, i32 0)
  %c = call i1 @check_ray(ptr %tree, %struct.Vec3f { float 11.0, float 0.0, float 0.0 }, %struct.Vec3f { float -0.25, float 0.0, float 1.0 }, float 4.0, i32 0)
  call void @pbrt_bvh_free(ptr %tree)
  call void @lml_free(ptr %ind)
  %both = and i1 %a, %b
  %all = and i1 %both, %c
  %result = zext i1 %all to i32
  ret i32 %result
}

define void @test_intersection() nounwind {
entry:
  %tiny = call i32 @tiny_direction()
  call void @lml_test_record(ptr @tiny_direction_name, i32 %tiny)
  %serial = call i32 @partition(i32 1)
  call void @lml_test_record(ptr @partition_serial_name, i32 %serial)
  %par = call i32 @partition(i32 4)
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
  %slabs = call i32 @check_slabs()
  call void @lml_test_record(ptr @slab_name, i32 %slabs)
  %flat = call i32 @check_tie(ptr @flat, i32 0, i32 1)
  call void @lml_test_record(ptr @flat_name, i32 %flat)
  %slope = call i32 @check_tie(ptr @slope, i32 1, i32 0)
  call void @lml_test_record(ptr @slope_name, i32 %slope)
  ret void
}
