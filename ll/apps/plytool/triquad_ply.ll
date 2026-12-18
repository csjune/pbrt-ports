; apps/plytool/triquad_ply.ll -- TriQuadMesh::Displace (recursive edge-bisection refinement + parallel image
; displacement + smooth vertex normal recomputation).

%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.TriQuadMesh = type {
  i32, i32, ; 0: n_verts, 1: v_cap
  ptr,      ; 2: p (3*n_verts float)
  ptr,      ; 3: n (3*n_verts float or null)
  ptr,      ; 4: uv (2*n_verts float or null)
  i32, i32, ; 5: n_tri_idx, 6: tri_cap
  ptr,      ; 7: tri_indices (i32*)
  i32, i32, ; 8: n_quad_idx, 9: quad_cap
  ptr,      ; 10: quad_indices (i32*)
  i32, i32, ptr ; 11..13: face count, capacity, IDs (triangles then quads)
}
%struct.EdgeMap = type { ptr, ptr, i64, i64 } ; keys(i64*), vals(i32*), cap, count
%struct.DispCtx = type { ptr, ptr, float, float } ; mesh*, img*, scale, uv_scale

declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare float @llvm.sqrt.f32(float)

declare i64 @lml_mix_bits(i64)
declare void @pbrt_err(ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare float @pbrt_image_bilerp(ptr, float, float, i32, i32)

declare i32 @lml_ply_triquad_to_triangles(ptr)
declare i32 @lml_ply_compute_smooth_normals(ptr)

@s_err_nouv = private unnamed_addr constant [57 x i8] c"Vertex uvs are currently required by Displace(). Sorry.\0A\00", align 1

; Keep face IDs in the same triangle-first order as LmlPlyTriQuadMesh.
define internal i32 @tq_push_tri_fi(ptr %m, i32 %fi) nounwind {
entry:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 11
  %cp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 12
  %dp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 13
  %n = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %n64 = sext i32 %n to i64
  %cap64 = sext i32 %cap to i64
  %need64 = add i64 %n64, 1
  %too_big = icmp sgt i64 %need64, 2147483647
  br i1 %too_big, label %ret0, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %cap64
  br i1 %grow, label %do_grow, label %store_it
do_grow:
  %c2 = shl i64 %cap64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 64
  %nc2 = select i1 %minc, i64 64, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 2147483647
  %ncap64 = select i1 %hi_c, i64 2147483647, i64 %nc2
  %cur = load ptr, ptr %dp, align 8
  %nbytes = shl i64 %ncap64, 2
  %newp = call ptr @lml_realloc(ptr %cur, i64 %nbytes)
  %is_null = icmp eq ptr %newp, null
  br i1 %is_null, label %ret0, label %upd_cap
upd_cap:
  %ncap = trunc i64 %ncap64 to i32
  store ptr %newp, ptr %dp, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %store_it
store_it:
  %arr = load ptr, ptr %dp, align 8
  %e0 = getelementptr i32, ptr %arr, i64 %n64
  store i32 %fi, ptr %e0, align 4
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %np, align 4
  ret i32 1
ret0:
  ret i32 0
}

; ============================================================================
; Dynamic Mesh Append Helpers (for Displace Edge-Bisection Refinement)
; ============================================================================

define internal i32 @tq_push_tri(ptr %m, i32 %v0, i32 %v1, i32 %v2) nounwind {
entry:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 5
  %cp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 6
  %dp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 7
  %n = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %n64 = sext i32 %n to i64
  %cap64 = sext i32 %cap to i64
  %need64 = add i64 %n64, 3
  %too_big = icmp sgt i64 %need64, 2147483647
  br i1 %too_big, label %ret0, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %cap64
  br i1 %grow, label %do_grow, label %store_it
do_grow:
  %c2 = shl i64 %cap64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 192
  %nc2 = select i1 %minc, i64 192, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 2147483647
  %ncap64 = select i1 %hi_c, i64 2147483647, i64 %nc2
  %cur = load ptr, ptr %dp, align 8
  %nbytes = shl i64 %ncap64, 2
  %newp = call ptr @lml_realloc(ptr %cur, i64 %nbytes)
  %is_null = icmp eq ptr %newp, null
  br i1 %is_null, label %ret0, label %upd_cap
upd_cap:
  %ncap = trunc i64 %ncap64 to i32
  store ptr %newp, ptr %dp, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %store_it
store_it:
  %arr = load ptr, ptr %dp, align 8
  %i1 = add i64 %n64, 1
  %i2 = add i64 %n64, 2
  %e0 = getelementptr i32, ptr %arr, i64 %n64
  %e1 = getelementptr i32, ptr %arr, i64 %i1
  %e2 = getelementptr i32, ptr %arr, i64 %i2
  store i32 %v0, ptr %e0, align 4
  store i32 %v1, ptr %e1, align 4
  store i32 %v2, ptr %e2, align 4
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %np, align 4
  ret i32 1
ret0:
  ret i32 0
}

define internal i32 @tq_append_vert(ptr %m, float %px, float %py, float %pz, float %nx, float %ny, float %nz, float %u, float %v) nounwind {
entry:
  %nvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 0
  %vcp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 1
  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %nv = load i32, ptr %nvp, align 4
  %vc = load i32, ptr %vcp, align 4
  %nv64 = sext i32 %nv to i64
  %vc64 = sext i32 %vc to i64
  %need64 = add i64 %nv64, 1
  %too_big = icmp sgt i64 %need64, 178956970
  br i1 %too_big, label %ret_fail, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %vc64
  br i1 %grow, label %do_grow, label %store_v
do_grow:
  %c2 = shl i64 %vc64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 64
  %nc2 = select i1 %minc, i64 64, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 178956970
  %nc64 = select i1 %hi_c, i64 178956970, i64 %nc2
  %p_cur = load ptr, ptr %pp, align 8
  %p_bytes = mul i64 %nc64, 12
  %p_new = call ptr @lml_realloc(ptr %p_cur, i64 %p_bytes)
  %p_null = icmp eq ptr %p_new, null
  br i1 %p_null, label %ret_fail, label %st_p_new
st_p_new:
  store ptr %p_new, ptr %pp, align 8
  %n_cur = load ptr, ptr %np, align 8
  %has_n = icmp ne ptr %n_cur, null
  br i1 %has_n, label %grow_n, label %chk_uv
grow_n:
  %n_new = call ptr @lml_realloc(ptr %n_cur, i64 %p_bytes)
  %n_null = icmp eq ptr %n_new, null
  br i1 %n_null, label %ret_fail, label %st_n_new
st_n_new:
  store ptr %n_new, ptr %np, align 8
  br label %chk_uv
chk_uv:
  %uv_cur = load ptr, ptr %uvp, align 8
  %has_uv = icmp ne ptr %uv_cur, null
  br i1 %has_uv, label %grow_uv, label %set_cap
grow_uv:
  %uv_bytes = shl i64 %nc64, 3
  %uv_new = call ptr @lml_realloc(ptr %uv_cur, i64 %uv_bytes)
  %uv_null = icmp eq ptr %uv_new, null
  br i1 %uv_null, label %ret_fail, label %st_uv_new
st_uv_new:
  store ptr %uv_new, ptr %uvp, align 8
  br label %set_cap
set_cap:
  %ncap = trunc i64 %nc64 to i32
  store i32 %ncap, ptr %vcp, align 4
  br label %store_v
store_v:
  %p_arr = load ptr, ptr %pp, align 8
  %b3 = mul i64 %nv64, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %pe0 = getelementptr float, ptr %p_arr, i64 %b3
  %pe1 = getelementptr float, ptr %p_arr, i64 %b3_1
  %pe2 = getelementptr float, ptr %p_arr, i64 %b3_2
  store float %px, ptr %pe0, align 4
  store float %py, ptr %pe1, align 4
  store float %pz, ptr %pe2, align 4
  %n_arr = load ptr, ptr %np, align 8
  %hn = icmp ne ptr %n_arr, null
  br i1 %hn, label %st_n, label %st_uv_chk
st_n:
  %ne0 = getelementptr float, ptr %n_arr, i64 %b3
  %ne1 = getelementptr float, ptr %n_arr, i64 %b3_1
  %ne2 = getelementptr float, ptr %n_arr, i64 %b3_2
  store float %nx, ptr %ne0, align 4
  store float %ny, ptr %ne1, align 4
  store float %nz, ptr %ne2, align 4
  br label %st_uv_chk
st_uv_chk:
  %uv_arr = load ptr, ptr %uvp, align 8
  %huv = icmp ne ptr %uv_arr, null
  br i1 %huv, label %st_uv, label %fin
st_uv:
  %b2 = shl i64 %nv64, 1
  %b2_1 = add i64 %b2, 1
  %ue0 = getelementptr float, ptr %uv_arr, i64 %b2
  %ue1 = getelementptr float, ptr %uv_arr, i64 %b2_1
  store float %u, ptr %ue0, align 4
  store float %v, ptr %ue1, align 4
  br label %fin
fin:
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %nvp, align 4
  ret i32 %nv
ret_fail:
  ret i32 -1
}

; ============================================================================
; Growing Edge-Split Hash Map (u64 edge_key -> i32 midpoint_vertex)
; ============================================================================

define internal i32 @emap_init(ptr %em, i64 %cap) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %f3 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 3
  store ptr null, ptr %f0, align 8
  store ptr null, ptr %f1, align 8
  store i64 0, ptr %f2, align 8
  store i64 0, ptr %f3, align 8
  %kb = shl i64 %cap, 3
  %vb = shl i64 %cap, 2
  %keys = call ptr @lml_alloc_zero(i64 %kb)
  %vals = call ptr @lml_alloc_zero(i64 %vb)
  %nk = icmp eq ptr %keys, null
  %nv = icmp eq ptr %vals, null
  %any_n = or i1 %nk, %nv
  br i1 %any_n, label %fail, label %fill
fail:
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %vals)
  ret i32 0
fill:
  %i = phi i64 [ 0, %entry ], [ %i1, %fill ]
  %vp = getelementptr i32, ptr %vals, i64 %i
  store i32 -1, ptr %vp, align 4
  %i1 = add i64 %i, 1
  %m = icmp ult i64 %i1, %cap
  br i1 %m, label %fill, label %st
st:
  store ptr %keys, ptr %f0, align 8
  store ptr %vals, ptr %f1, align 8
  store i64 %cap, ptr %f2, align 8
  store i64 0, ptr %f3, align 8
  ret i32 1
}

define internal void @emap_free(ptr %em) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %k = load ptr, ptr %f0, align 8
  %v = load ptr, ptr %f1, align 8
  call void @lml_free(ptr %k)
  call void @lml_free(ptr %v)
  ret void
}

define internal i32 @emap_get(ptr %em, i64 %key) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %keys = load ptr, ptr %f0, align 8
  %vals = load ptr, ptr %f1, align 8
  %cap = load i64, ptr %f2, align 8
  %mask = sub i64 %cap, 1
  %h = call i64 @lml_mix_bits(i64 %key)
  %s0 = and i64 %h, %mask
  br label %probe
probe:
  %s = phi i64 [ %s0, %entry ], [ %sn, %next ]
  %vp = getelementptr i32, ptr %vals, i64 %s
  %v = load i32, ptr %vp, align 4
  %emp = icmp eq i32 %v, -1
  br i1 %emp, label %miss, label %chk
chk:
  %kp = getelementptr i64, ptr %keys, i64 %s
  %k = load i64, ptr %kp, align 8
  %hit = icmp eq i64 %k, %key
  br i1 %hit, label %found, label %next
next:
  %s1 = add i64 %s, 1
  %sn = and i64 %s1, %mask
  br label %probe
found:
  ret i32 %v
miss:
  ret i32 -1
}

define internal void @emap_insert_raw(ptr %keys, ptr %vals, i64 %mask, i64 %key, i32 %val) nounwind {
entry:
  %h = call i64 @lml_mix_bits(i64 %key)
  %s0 = and i64 %h, %mask
  br label %probe
probe:
  %s = phi i64 [ %s0, %entry ], [ %sn, %next ]
  %vp = getelementptr i32, ptr %vals, i64 %s
  %v = load i32, ptr %vp, align 4
  %emp = icmp eq i32 %v, -1
  br i1 %emp, label %put, label %next
next:
  %s1 = add i64 %s, 1
  %sn = and i64 %s1, %mask
  br label %probe
put:
  %kp = getelementptr i64, ptr %keys, i64 %s
  store i64 %key, ptr %kp, align 8
  store i32 %val, ptr %vp, align 4
  ret void
}

define internal i32 @emap_put(ptr %em, i64 %key, i32 %val) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %f3 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 3
  %cap = load i64, ptr %f2, align 8
  %cnt = load i64, ptr %f3, align 8
  %cnt2 = shl i64 %cnt, 1
  %need_grow = icmp uge i64 %cnt2, %cap
  br i1 %need_grow, label %rehash, label %ins
rehash:
  %cap_hi = icmp uge i64 %cap, 536870912
  br i1 %cap_hi, label %fail, label %rehash_go
rehash_go:
  %okeys = load ptr, ptr %f0, align 8
  %ovals = load ptr, ptr %f1, align 8
  %ncap = shl i64 %cap, 1
  %nmask = sub i64 %ncap, 1
  %nkb = shl i64 %ncap, 3
  %nvb = shl i64 %ncap, 2
  %nkeys = call ptr @lml_alloc_zero(i64 %nkb)
  %nvals = call ptr @lml_alloc_zero(i64 %nvb)
  %nk_n = icmp eq ptr %nkeys, null
  %nv_n = icmp eq ptr %nvals, null
  %r_oom = or i1 %nk_n, %nv_n
  br i1 %r_oom, label %rehash_fail, label %rfill
rehash_fail:
  call void @lml_free(ptr %nkeys)
  call void @lml_free(ptr %nvals)
  ret i32 0
rfill:
  %ri = phi i64 [ 0, %rehash_go ], [ %ri1, %rfill ]
  %rvp = getelementptr i32, ptr %nvals, i64 %ri
  store i32 -1, ptr %rvp, align 4
  %ri1 = add i64 %ri, 1
  %rm = icmp ult i64 %ri1, %ncap
  br i1 %rm, label %rfill, label %rmove
rmove:
  %mi = phi i64 [ 0, %rfill ], [ %mi1, %rmove_next ]
  %mm = icmp ult i64 %mi, %cap
  br i1 %mm, label %rmove_body, label %rdone
rmove_body:
  %ovp = getelementptr i32, ptr %ovals, i64 %mi
  %ov = load i32, ptr %ovp, align 4
  %has_v = icmp ne i32 %ov, -1
  br i1 %has_v, label %rins, label %rmove_next
rins:
  %okp = getelementptr i64, ptr %okeys, i64 %mi
  %ok = load i64, ptr %okp, align 8
  call void @emap_insert_raw(ptr %nkeys, ptr %nvals, i64 %nmask, i64 %ok, i32 %ov)
  br label %rmove_next
rmove_next:
  %mi1 = add i64 %mi, 1
  br label %rmove
rdone:
  call void @lml_free(ptr %okeys)
  call void @lml_free(ptr %ovals)
  store ptr %nkeys, ptr %f0, align 8
  store ptr %nvals, ptr %f1, align 8
  store i64 %ncap, ptr %f2, align 8
  br label %ins
ins:
  %keys = load ptr, ptr %f0, align 8
  %vals = load ptr, ptr %f1, align 8
  %cur_cap = load i64, ptr %f2, align 8
  %mask = sub i64 %cur_cap, 1
  call void @emap_insert_raw(ptr %keys, ptr %vals, i64 %mask, i64 %key, i32 %val)
  %cnt1 = add i64 %cnt, 1
  store i64 %cnt1, ptr %f3, align 8
  ret i32 1
fail:
  ret i32 0
}

; ============================================================================
; Recursive Edge-Bisection Refinement + Parallel Displacement
; ============================================================================

define internal float @vert_dist(ptr %p_arr, i32 %a, i32 %b) nounwind memory(read) alwaysinline {
entry:
  %a64 = sext i32 %a to i64
  %b64 = sext i32 %b to i64
  %oa = mul i64 %a64, 3
  %ob = mul i64 %b64, 3
  %oa1 = add i64 %oa, 1
  %oa2 = add i64 %oa, 2
  %ob1 = add i64 %ob, 1
  %ob2 = add i64 %ob, 2
  %paxp = getelementptr float, ptr %p_arr, i64 %oa
  %payp = getelementptr float, ptr %p_arr, i64 %oa1
  %pazp = getelementptr float, ptr %p_arr, i64 %oa2
  %pbxp = getelementptr float, ptr %p_arr, i64 %ob
  %pbyp = getelementptr float, ptr %p_arr, i64 %ob1
  %pbzp = getelementptr float, ptr %p_arr, i64 %ob2
  %ax = load float, ptr %paxp, align 4
  %ay = load float, ptr %payp, align 4
  %az = load float, ptr %pazp, align 4
  %bx = load float, ptr %pbxp, align 4
  %by = load float, ptr %pbyp, align 4
  %bz = load float, ptr %pbzp, align 4
  %dx = fsub float %ax, %bx
  %dy = fsub float %ay, %by
  %dz = fsub float %az, %bz
  %x2 = fmul float %dx, %dx
  %y2 = fmul float %dy, %dy
  %z2 = fmul float %dz, %dz
  %s0 = fadd float %x2, %y2
  %s = fadd float %s0, %z2
  %d = call float @llvm.sqrt.f32(float %s)
  ret float %d
}

define internal void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %v0, i32 %v1, i32 %v2, i32 %depth, ptr %err_p) nounwind {
entry:
  %ef = load i32, ptr %err_p, align 4
  %has_err = icmp ne i32 %ef, 0
  br i1 %has_err, label %ret_abort, label %check_edges
ret_abort:
  ret void

check_edges:
  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %p_arr = load ptr, ptr %pp, align 8
  %d01 = call float @vert_dist(ptr %p_arr, i32 %v0, i32 %v1)
  %d12 = call float @vert_dist(ptr %p_arr, i32 %v1, i32 %v2)
  %d20 = call float @vert_dist(ptr %p_arr, i32 %v2, i32 %v0)

  ; Stop if depth >= 32, max_dist <= 0 / NaN / Inf, any edge non-finite, or all edges < max_dist
  %at_cap = icmp sge i32 %depth, 32
  %nf0 = fcmp uge float %d01, 0x7FF0000000000000
  %nf1 = fcmp uge float %d12, 0x7FF0000000000000
  %nf2 = fcmp uge float %d20, 0x7FF0000000000000
  %nf01 = or i1 %nf0, %nf1
  %any_nf = or i1 %nf01, %nf2
  %c0 = fcmp ult float %d01, %max_dist
  %c1 = fcmp ult float %d12, %max_dist
  %c2 = fcmp ult float %d20, %max_dist
  %c01 = and i1 %c0, %c1
  %all_ok = and i1 %c01, %c2
  %bad_md0 = fcmp ule float %max_dist, 0.0
  %bad_md1 = fcmp uge float %max_dist, 0x7FF0000000000000
  %bad_md = or i1 %bad_md0, %bad_md1
  %stop0 = or i1 %all_ok, %bad_md
  %stop1 = or i1 %stop0, %at_cap
  %stop = or i1 %stop1, %any_nf
  br i1 %stop, label %emit, label %pick_longest
emit:
  %pok = call i32 @tq_push_tri(ptr %m, i32 %v0, i32 %v1, i32 %v2)
  %pbad = icmp eq i32 %pok, 0
  br i1 %pbad, label %set_err, label %ret_ok
set_err:
  store i32 1, ptr %err_p, align 4
  ret void
ret_ok:
  ret void

pick_longest:
  %g01_12 = fcmp ogt float %d01, %d12
  br i1 %g01_12, label %cmp01_20, label %cmp12_20
cmp01_20:
  %g01_20 = fcmp ogt float %d01, %d20
  %a0 = select i1 %g01_20, i32 %v0, i32 %v2
  %b0 = select i1 %g01_20, i32 %v1, i32 %v0
  %c0_v = select i1 %g01_20, i32 %v2, i32 %v1
  %dmax0 = select i1 %g01_20, float %d01, float %d20
  br label %got_order
cmp12_20:
  %g12_20 = fcmp ogt float %d12, %d20
  %a1 = select i1 %g12_20, i32 %v1, i32 %v2
  %b1 = select i1 %g12_20, i32 %v2, i32 %v0
  %c1_v = select i1 %g12_20, i32 %v0, i32 %v1
  %dmax1 = select i1 %g12_20, float %d12, float %d20
  br label %got_order

got_order:
  %va = phi i32 [ %a0, %cmp01_20 ], [ %a1, %cmp12_20 ]
  %vb = phi i32 [ %b0, %cmp01_20 ], [ %b1, %cmp12_20 ]
  %vc = phi i32 [ %c0_v, %cmp01_20 ], [ %c1_v, %cmp12_20 ]
  %dmax = phi float [ %dmax0, %cmp01_20 ], [ %dmax1, %cmp12_20 ]
  %swap = icmp sgt i32 %va, %vb
  %elo = select i1 %swap, i32 %vb, i32 %va
  %ehi = select i1 %swap, i32 %va, i32 %vb
  %elo64 = zext i32 %elo to i64
  %ehi64 = zext i32 %ehi to i64
  %ek0 = shl i64 %elo64, 32
  %ekey = or i64 %ek0, %ehi64
  %found = call i32 @emap_get(ptr %em, i64 %ekey)
  %has_mid = icmp ne i32 %found, -1
  br i1 %has_mid, label %chk_shorten, label %make_mid

make_mid:
  ; Compute midpoint p, n, uv
  %p_arr2 = load ptr, ptr %pp, align 8
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %n_arr = load ptr, ptr %np, align 8
  %uv_arr = load ptr, ptr %uvp, align 8
  %va64 = sext i32 %va to i64
  %vb64 = sext i32 %vb to i64
  %oa = mul i64 %va64, 3
  %ob = mul i64 %vb64, 3
  %oa1 = add i64 %oa, 1
  %oa2 = add i64 %oa, 2
  %ob1 = add i64 %ob, 1
  %ob2 = add i64 %ob, 2

  %paxp = getelementptr float, ptr %p_arr2, i64 %oa
  %payp = getelementptr float, ptr %p_arr2, i64 %oa1
  %pazp = getelementptr float, ptr %p_arr2, i64 %oa2
  %pbxp = getelementptr float, ptr %p_arr2, i64 %ob
  %pbyp = getelementptr float, ptr %p_arr2, i64 %ob1
  %pbzp = getelementptr float, ptr %p_arr2, i64 %ob2
  %pax = load float, ptr %paxp, align 4
  %pay = load float, ptr %payp, align 4
  %paz = load float, ptr %pazp, align 4
  %pbx = load float, ptr %pbxp, align 4
  %pby = load float, ptr %pbyp, align 4
  %pbz = load float, ptr %pbzp, align 4
  %spx = fadd float %pax, %pbx
  %spy = fadd float %pay, %pby
  %spz = fadd float %paz, %pbz
  %mpx = fmul float %spx, 0.5
  %mpy = fmul float %spy, 0.5
  %mpz = fmul float %spz, 0.5

  ; Midpoint normal (normalized if nonzero)
  %naxp = getelementptr float, ptr %n_arr, i64 %oa
  %nayp = getelementptr float, ptr %n_arr, i64 %oa1
  %nazp = getelementptr float, ptr %n_arr, i64 %oa2
  %nbxp = getelementptr float, ptr %n_arr, i64 %ob
  %nbyp = getelementptr float, ptr %n_arr, i64 %ob1
  %nbzp = getelementptr float, ptr %n_arr, i64 %ob2
  %nax = load float, ptr %naxp, align 4
  %nay = load float, ptr %nayp, align 4
  %naz = load float, ptr %nazp, align 4
  %nbx = load float, ptr %nbxp, align 4
  %nby = load float, ptr %nbyp, align 4
  %nbz = load float, ptr %nbzp, align 4
  %snx = fadd float %nax, %nbx
  %sny = fadd float %nay, %nby
  %snz = fadd float %naz, %nbz
  %nx2 = fmul float %snx, %snx
  %ny2 = fmul float %sny, %sny
  %nz2 = fmul float %snz, %snz
  %ns0 = fadd float %nx2, %ny2
  %nlsq = fadd float %ns0, %nz2
  %npos = fcmp ogt float %nlsq, 0.0
  %nlen = call float @llvm.sqrt.f32(float %nlsq)
  %qnx = fdiv float %snx, %nlen
  %qny = fdiv float %sny, %nlen
  %qnz = fdiv float %snz, %nlen
  %mnx = select i1 %npos, float %qnx, float %snx
  %mny = select i1 %npos, float %qny, float %sny
  %mnz = select i1 %npos, float %qnz, float %snz

  ; Midpoint UV
  %ua = shl i64 %va64, 1
  %ub = shl i64 %vb64, 1
  %ua1 = add i64 %ua, 1
  %ub1 = add i64 %ub, 1
  %uaxp = getelementptr float, ptr %uv_arr, i64 %ua
  %uayp = getelementptr float, ptr %uv_arr, i64 %ua1
  %ubxp = getelementptr float, ptr %uv_arr, i64 %ub
  %ubyp = getelementptr float, ptr %uv_arr, i64 %ub1
  %uax = load float, ptr %uaxp, align 4
  %uay = load float, ptr %uayp, align 4
  %ubx = load float, ptr %ubxp, align 4
  %uby = load float, ptr %ubyp, align 4
  %sux = fadd float %uax, %ubx
  %suy = fadd float %uay, %uby
  %mux = fmul float %sux, 0.5
  %muy = fmul float %suy, 0.5

  %new_mid = call i32 @tq_append_vert(ptr %m, float %mpx, float %mpy, float %mpz, float %mnx, float %mny, float %mnz, float %mux, float %muy)
  %mid_bad = icmp slt i32 %new_mid, 0
  br i1 %mid_bad, label %set_err, label %put_mid
put_mid:
  %em_ok = call i32 @emap_put(ptr %em, i64 %ekey, i32 %new_mid)
  %em_bad = icmp eq i32 %em_ok, 0
  br i1 %em_bad, label %set_err, label %chk_shorten

chk_shorten:
  %vmid = phi i32 [ %found, %got_order ], [ %new_mid, %put_mid ]
  ; Stop splitting if midpoint does not strictly shorten the split edge
  %p_arr3 = load ptr, ptr %pp, align 8
  %da_m = call float @vert_dist(ptr %p_arr3, i32 %va, i32 %vmid)
  %db_m = call float @vert_dist(ptr %p_arr3, i32 %vmid, i32 %vb)
  %sh_a = fcmp olt float %da_m, %dmax
  %sh_b = fcmp olt float %db_m, %dmax
  %shortened = and i1 %sh_a, %sh_b
  br i1 %shortened, label %recurse, label %emit

recurse:
  %depth1 = add i32 %depth, 1
  call void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %va, i32 %vmid, i32 %vc, i32 %depth1, ptr %err_p)
  call void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %vmid, i32 %vb, i32 %vc, i32 %depth1, ptr %err_p)
  ret void
}

define internal void @displace_worker(i64 %start, i64 %end, i32 %tid, ptr %vctx) nounwind {
entry:
  %f0 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 0
  %f1 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 1
  %f2 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 2
  %f3 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 3
  %m = load ptr, ptr %f0, align 8
  %img = load ptr, ptr %f1, align 8
  %scale = load float, ptr %f2, align 4
  %uv_scale = load float, ptr %f3, align 4

  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %p_arr = load ptr, ptr %pp, align 8
  %n_arr = load ptr, ptr %np, align 8
  %uv_arr = load ptr, ptr %uvp, align 8

  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %nch = load i32, ptr %chp, align 4
  %nch_f = sitofp i32 %nch to float
  br label %loop

loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %more = icmp slt i64 %i, %end
  br i1 %more, label %body, label %done
body:
  %b2 = shl i64 %i, 1
  %b2_1 = add i64 %b2, 1
  %up = getelementptr float, ptr %uv_arr, i64 %b2
  %vp = getelementptr float, ptr %uv_arr, i64 %b2_1
  %u0 = load float, ptr %up, align 4
  %v0 = load float, ptr %vp, align 4
  %su = fmul float %uv_scale, %u0
  %sv0 = fmul float %uv_scale, %v0
  %sv = fsub float 1.0, %sv0
  ; Average across all image channels with WrapMode::Repeat (2)
  br label %ch_loop
ch_loop:
  %c = phi i32 [ 0, %body ], [ %c1, %ch_loop ]
  %acc = phi float [ 0.0, %body ], [ %acc1, %ch_loop ]
  %cv = call float @pbrt_image_bilerp(ptr %img, float %su, float %sv, i32 %c, i32 2)
  %acc1 = fadd float %acc, %cv
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %nch
  br i1 %cm, label %ch_loop, label %apply
apply:
  %d = fdiv float %acc1, %nch_f
  %ds = fmul float %d, %scale
  %b3 = mul i64 %i, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %pxp = getelementptr float, ptr %p_arr, i64 %b3
  %pyp = getelementptr float, ptr %p_arr, i64 %b3_1
  %pzp = getelementptr float, ptr %p_arr, i64 %b3_2
  %nxp = getelementptr float, ptr %n_arr, i64 %b3
  %nyp = getelementptr float, ptr %n_arr, i64 %b3_1
  %nzp = getelementptr float, ptr %n_arr, i64 %b3_2
  %px = load float, ptr %pxp, align 4
  %py = load float, ptr %pyp, align 4
  %pz = load float, ptr %pzp, align 4
  %nx = load float, ptr %nxp, align 4
  %ny = load float, ptr %nyp, align 4
  %nz = load float, ptr %nzp, align 4
  %dx = fmul float %ds, %nx
  %dy = fmul float %ds, %ny
  %dz = fmul float %ds, %nz
  %rx = fadd float %px, %dx
  %ry = fadd float %py, %dy
  %rz = fadd float %pz, %dz
  store float %rx, ptr %pxp, align 4
  store float %ry, ptr %pyp, align 4
  store float %rz, ptr %pzp, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
done:
  ret void
}

define dso_local i32 @tq_displace(ptr %m, ptr %img, float %scale, float %uv_scale, float %edge_len) nounwind {
entry:
  %em = alloca %struct.EdgeMap, align 8
  %ctx = alloca %struct.DispCtx, align 8
  %ref_err = alloca i32, align 4
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %uv = load ptr, ptr %uvp, align 8
  %no_uv = icmp eq ptr %uv, null
  br i1 %no_uv, label %fail_uv, label %prep
fail_uv:
  call void @pbrt_err(ptr @s_err_nouv)
  ret i32 0

prep:
  %conv_ok = call i32 @lml_ply_triquad_to_triangles(ptr %m)
  %conv_bad = icmp eq i32 %conv_ok, 0
  br i1 %conv_bad, label %ret_fail, label %chk_n
chk_n:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %n_cur = load ptr, ptr %np, align 8
  %no_n = icmp eq ptr %n_cur, null
  br i1 %no_n, label %comp_n, label %save_tris
comp_n:
  %cn_ok = call i32 @lml_ply_compute_smooth_normals(ptr %m)
  %cn_bad = icmp eq i32 %cn_ok, 0
  br i1 %cn_bad, label %ret_fail, label %save_tris

save_tris:
  %ntip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 5
  %tip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 7
  %old_nti = load i32, ptr %ntip, align 4
  %old_ti_src = load ptr, ptr %tip, align 8
  %old_bytes0 = sext i32 %old_nti to i64
  %old_bytes = shl i64 %old_bytes0, 2
  %oz = icmp sle i64 %old_bytes, 0
  %alloc_b = select i1 %oz, i64 4, i64 %old_bytes
  %old_ti = call ptr @lml_alloc_zero(i64 %alloc_b)
  %oti_null = icmp eq ptr %old_ti, null
  br i1 %oti_null, label %ret_fail, label %chk_copy
chk_copy:
  br i1 %oz, label %do_ref_prep, label %do_copy
do_copy:
  call void @llvm.memcpy.p0.p0.i64(ptr %old_ti, ptr %old_ti_src, i64 %old_bytes, i1 false)
  br label %do_ref_prep
do_ref_prep:
  store i32 0, ptr %ntip, align 4
  %em_ok = call i32 @emap_init(ptr %em, i64 256)
  %em_bad = icmp eq i32 %em_ok, 0
  br i1 %em_bad, label %fail_em, label %ref_start
fail_em:
  call void @lml_free(ptr %old_ti)
  ret i32 0
ref_start:
  store i32 0, ptr %ref_err, align 4
  %ntris = sdiv i32 %old_nti, 3
  %nfip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 11
  %ficap_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 12
  %fip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 13
  %old_nfi = load i32, ptr %nfip, align 4
  %old_fi = load ptr, ptr %fip, align 8
  store i32 0, ptr %nfip, align 4
  store i32 0, ptr %ficap_p, align 4
  store ptr null, ptr %fip, align 8
  br label %ref_loop

ref_loop:
  %ri = phi i32 [ 0, %ref_start ], [ %ri1, %ref_next ]
  %rm = icmp slt i32 %ri, %ntris
  br i1 %rm, label %ref_step, label %ref_done
ref_step:
  %ri64 = sext i32 %ri to i64
  %b3 = mul i64 %ri64, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %p0 = getelementptr i32, ptr %old_ti, i64 %b3
  %p1 = getelementptr i32, ptr %old_ti, i64 %b3_1
  %p2 = getelementptr i32, ptr %old_ti, i64 %b3_2
  %v0 = load i32, ptr %p0, align 4
  %v1 = load i32, ptr %p1, align 4
  %v2 = load i32, ptr %p2, align 4
  call void @tq_refine(ptr %m, ptr %em, float %edge_len, i32 %v0, i32 %v1, i32 %v2, i32 0, ptr %ref_err)
  ; All triangles generated from this one inherit its face index (#556)
  %ofi_nn = icmp ne ptr %old_fi, null
  %ofi_in = icmp slt i32 %ri, %old_nfi
  %has_ofi = and i1 %ofi_nn, %ofi_in
  br i1 %has_ofi, label %inh_fi_init, label %ref_next
inh_fi_init:
  %ofi_p = getelementptr i32, ptr %old_fi, i64 %ri64
  %orig_fi = load i32, ptr %ofi_p, align 4
  %cur_nti = load i32, ptr %ntip, align 4
  %cur_ntris = sdiv i32 %cur_nti, 3
  br label %inh_fi_loop
inh_fi_loop:
  %cur_nfi = load i32, ptr %nfip, align 4
  %need_fi = icmp slt i32 %cur_nfi, %cur_ntris
  br i1 %need_fi, label %inh_fi_push, label %ref_next
inh_fi_push:
  %fi_ok = call i32 @tq_push_tri_fi(ptr %m, i32 %orig_fi)
  %fi_bad = icmp eq i32 %fi_ok, 0
  br i1 %fi_bad, label %inh_fi_err, label %inh_fi_loop
inh_fi_err:
  store i32 1, ptr %ref_err, align 4
  br label %ref_next
ref_next:
  %ri1 = add i32 %ri, 1
  br label %ref_loop

ref_done:
  call void @lml_free(ptr %old_fi)
  call void @lml_free(ptr %old_ti)
  call void @emap_free(ptr %em)
  %rerr = load i32, ptr %ref_err, align 4
  %rerr_bad = icmp ne i32 %rerr, 0
  br i1 %rerr_bad, label %ret_fail, label %do_disp

do_disp:
  ; Parallel vertex displacement
  %c0 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 3
  store ptr %m, ptr %c0, align 8
  store ptr %img, ptr %c1, align 8
  store float %scale, ptr %c2, align 4
  store float %uv_scale, ptr %c3, align 4
  %nvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 0
  %nv = load i32, ptr %nvp, align 4
  %nv64 = sext i32 %nv to i64
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 64, ptr @displace_worker, ptr %ctx)

  ; Recompute smooth normals
  %cn2_ok = call i32 @lml_ply_compute_smooth_normals(ptr %m)
  %cn2_bad = icmp eq i32 %cn2_ok, 0
  br i1 %cn2_bad, label %ret_fail, label %finish_disp
finish_disp:
  ret i32 1
ret_fail:
  ret i32 0
}
