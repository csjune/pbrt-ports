; lib/runtime/stats.ll -- Lock-free atomic statistics counters for pbrt-ll.

%struct.LmlByteBuf = type { ptr, i32, i32 }
; 0: name (ptr), 1: kind (0=counter, 1=ratio, 2=memory), 2: val (i64), 3: denom (i64)
%struct.PbrtStatSlot = type { ptr, i32, i32, i64, i64 }

declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_stdout_write(ptr, i32)
declare void @lml_fmt_i64(ptr, i64)

@g_stat_slots = internal global [128 x %struct.PbrtStatSlot] zeroinitializer, align 8
@g_stat_count = internal global i32 0, align 4

@s_stat_hdr = private unnamed_addr constant [13 x i8] c"Statistics:\0A\00", align 1
@s_stat_ind = private unnamed_addr constant [5 x i8] c"    \00", align 1
@s_stat_sep = private unnamed_addr constant [3 x i8] c": \00", align 1
@s_stat_sl = private unnamed_addr constant [4 x i8] c" / \00", align 1
@s_stat_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1

define dso_local void @pbrt_stat_reset() nounwind {
entry:
  store atomic i32 0, ptr @g_stat_count release, align 4
  br label %clr_loop
clr_loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %clr_loop ]
  %sp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i
  %f0 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 0
  %f3 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 4
  store atomic ptr null, ptr %f0 release, align 8
  store atomic i64 0, ptr %f3 release, align 8
  store atomic i64 0, ptr %f4 release, align 8
  %i1 = add i64 %i, 1
  %more = icmp ult i64 %i1, 128
  br i1 %more, label %clr_loop, label %done
done:
  ret void
}

define dso_local i32 @pbrt_stat_register(ptr %name, i32 %kind) nounwind {
entry:
  %bad_name = icmp eq ptr %name, null
  br i1 %bad_name, label %full, label %cas_loop
cas_loop:
  %cur = load atomic i32, ptr @g_stat_count acquire, align 4
  %oob = icmp uge i32 %cur, 128
  br i1 %oob, label %full, label %try_cas
try_cas:
  %next = add i32 %cur, 1
  %res = cmpxchg ptr @g_stat_count, i32 %cur, i32 %next acq_rel acquire
  %ok = extractvalue { i32, i1 } %res, 1
  br i1 %ok, label %init_slot, label %cas_loop
init_slot:
  %i64 = zext i32 %cur to i64
  %sp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64
  %f0 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 4
  store i32 %kind, ptr %f1, align 4
  store atomic i64 0, ptr %f3 release, align 8
  store atomic i64 0, ptr %f4 release, align 8
  store atomic ptr %name, ptr %f0 release, align 8
  ret i32 %cur
full:
  ret i32 -1
}

define dso_local void @pbrt_stat_add(i32 %slot_id, i64 %delta) nounwind {
entry:
  %ok1 = icmp sge i32 %slot_id, 0
  %ok2 = icmp slt i32 %slot_id, 128
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %do_add, label %done
do_add:
  %i64 = zext i32 %slot_id to i64
  %vp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64, i32 3
  %old = atomicrmw add ptr %vp, i64 %delta monotonic, align 8
  br label %done
done:
  ret void
}

define dso_local void @pbrt_stat_add_ratio(i32 %slot_id, i64 %num, i64 %den) nounwind {
entry:
  %ok1 = icmp sge i32 %slot_id, 0
  %ok2 = icmp slt i32 %slot_id, 128
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %do_add, label %done
do_add:
  %i64 = zext i32 %slot_id to i64
  %vp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64, i32 3
  %dp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64, i32 4
  %o1 = atomicrmw add ptr %vp, i64 %num monotonic, align 8
  %o2 = atomicrmw add ptr %dp, i64 %den monotonic, align 8
  br label %done
done:
  ret void
}

define dso_local i64 @pbrt_stat_get(i32 %slot_id) nounwind {
entry:
  %ok1 = icmp sge i32 %slot_id, 0
  %ok2 = icmp slt i32 %slot_id, 128
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %do_ld, label %ret0
do_ld:
  %i64 = zext i32 %slot_id to i64
  %vp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64, i32 3
  %v = load atomic i64, ptr %vp acquire, align 8
  ret i64 %v
ret0:
  ret i64 0
}

define dso_local void @pbrt_stat_print() nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  %cnt0 = load atomic i32, ptr @g_stat_count acquire, align 4
  %cap = icmp sgt i32 %cnt0, 128
  %cnt = select i1 %cap, i32 128, i32 %cnt0
  %any = icmp sgt i32 %cnt, 0
  br i1 %any, label %emit, label %done
emit:
  call void @lml_buf_init(ptr %buf)
  %h = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_stat_hdr)
  br label %loop
loop:
  %i = phi i32 [ 0, %emit ], [ %i1, %iter_next ]
  %i64 = zext i32 %i to i64
  %sp = getelementptr [128 x %struct.PbrtStatSlot], ptr @g_stat_slots, i64 0, i64 %i64
  %np = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 0
  %kp = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 1
  %vp = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 3
  %dp = getelementptr %struct.PbrtStatSlot, ptr %sp, i64 0, i32 4
  %nm = load atomic ptr, ptr %np acquire, align 8
  %nm_null = icmp eq ptr %nm, null
  br i1 %nm_null, label %iter_next, label %emit_slot
emit_slot:
  %kd = load i32, ptr %kp, align 4
  %vv = load atomic i64, ptr %vp acquire, align 8
  %dv = load atomic i64, ptr %dp acquire, align 8
  %p1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_stat_ind)
  %p2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %nm)
  %p3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_stat_sep)
  call void @lml_fmt_i64(ptr %buf, i64 %vv)
  %is_rat = icmp eq i32 %kd, 1
  br i1 %is_rat, label %emit_rat, label %emit_nl
emit_rat:
  %p4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_stat_sl)
  call void @lml_fmt_i64(ptr %buf, i64 %dv)
  br label %emit_nl
emit_nl:
  %p5 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_stat_nl)
  br label %iter_next
iter_next:
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, %cnt
  br i1 %more, label %loop, label %flush
flush:
  %bp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %bp, align 8
  %len = load i32, ptr %lp, align 4
  %ok_w0 = icmp ne ptr %data, null
  %ok_w1 = icmp sgt i32 %len, 0
  %ok_w = and i1 %ok_w0, %ok_w1
  br i1 %ok_w, label %do_write, label %free_buf
do_write:
  call void @lml_stdout_write(ptr %data, i32 %len)
  br label %free_buf
free_buf:
  call void @lml_buf_free(ptr %buf)
  br label %done
done:
  ret void
}
