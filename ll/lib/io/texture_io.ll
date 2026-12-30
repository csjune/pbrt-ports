; SPDX-License-Identifier: Apache-2.0
; Per-texture file decoding. Shared codecs own and validate the LML image.
; For PNG16, apply the renderer transfer before rounding samples to half.

%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare i32 @lml_img_decode_with_flags(ptr, i64, ptr, i32)
declare i32 @lml_zlib_decompress(ptr, i64, ptr, i64, ptr)
declare i32 @lml_str_len(ptr captures(none)) nounwind memory(read)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr) nounwind memory(read)
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare i16 @lml_f32_to_half(float) nounwind memory(none)
declare float @llvm.fma.f32(float, float, float)
declare i16 @llvm.bswap.i16(i16)
declare i32 @llvm.bswap.i32(i32)
declare i32 @llvm.abs.i32(i32, i1 immarg)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)
@tga = private unnamed_addr constant [5 x i8] c".tga\00"

define internal i16 @pack16(float %x, i1 %srgb) nounwind memory(none) {
entry:
  br i1 %srgb, label %curve, label %finish
curve:
  %small = fcmp ole float %x, f0x3D25AEE6
  br i1 %small, label %toe, label %poly
toe:
  %linear = fmul float %x, f0x3D9E8391
  br label %finish
poly:
  %p0 = call float @llvm.fma.f32(float %x, float f0xC2102ED3, float f0xC23DDE7B)
  %p1 = call float @llvm.fma.f32(float %x, float %p0, float f0xC1333068)
  %p2 = call float @llvm.fma.f32(float %x, float %p1, float f0xBF3D170A)
  %p3 = call float @llvm.fma.f32(float %x, float %p2, float f0xBC864B4D)
  %q0 = call float @llvm.fma.f32(float %x, float f0x3F800000, float f0xC191CE54)
  %q1 = call float @llvm.fma.f32(float %x, float %q0, float f0xC26C62B8)
  %q2 = call float @llvm.fma.f32(float %x, float %q1, float f0xC199209D)
  %q3 = call float @llvm.fma.f32(float %x, float %q2, float f0xBB8BA3E4)
  %ratio = fdiv float %p3, %q3
  %decoded = fmul float %ratio, %x
  br label %finish
finish:
  %value = phi float [ %x, %entry ], [ %linear, %toe ], [ %decoded, %poly ]
  %half = call i16 @lml_f32_to_half(float %value)
  ret i16 %half
}

define internal i32 @be16(ptr %p) nounwind memory(argmem: read) {
entry:
  %raw = load i16, ptr %p, align 1
  %x = call i16 @llvm.bswap.i16(i16 %raw)
  %v = zext i16 %x to i32
  ret i32 %v
}

define internal i8 @expand5(i16 %value) nounwind memory(none) {
entry:
  %five = and i16 %value, 31
  %high = shl i16 %five, 3
  %low = lshr i16 %five, 2
  %wide = or i16 %high, %low
  %result = trunc i16 %wide to i8
  ret i8 %result
}

define internal void @tga_pixel(ptr %src, ptr %dst, i32 %bits, i32 %nc) nounwind memory(argmem: readwrite) {
entry:
  %gray = icmp slt i32 %nc, 3
  br i1 %gray, label %copy, label %color
copy:
  %n = zext i32 %nc to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %n, i1 false)
  ret void
color:
  %small = icmp ule i32 %bits, 16
  br i1 %small, label %packed, label %bgr
packed:
  %pixel = load i16, ptr %src, align 1
  %r5 = lshr i16 %pixel, 10
  %g5 = lshr i16 %pixel, 5
  %pr = call i8 @expand5(i16 %r5)
  %pg = call i8 @expand5(i16 %g5)
  %pb = call i8 @expand5(i16 %pixel)
  br label %rgb
bgr:
  %s1 = getelementptr i8, ptr %src, i64 1
  %s2 = getelementptr i8, ptr %src, i64 2
  %bb = load i8, ptr %src, align 1
  %bg = load i8, ptr %s1, align 1
  %br = load i8, ptr %s2, align 1
  br label %rgb
rgb:
  %r = phi i8 [ %pr, %packed ], [ %br, %bgr ]
  %g = phi i8 [ %pg, %packed ], [ %bg, %bgr ]
  %b = phi i8 [ %pb, %packed ], [ %bb, %bgr ]
  %d1 = getelementptr i8, ptr %dst, i64 1
  %d2 = getelementptr i8, ptr %dst, i64 2
  store i8 %r, ptr %dst, align 1
  store i8 %g, ptr %d1, align 1
  store i8 %b, ptr %d2, align 1
  %alpha = icmp eq i32 %nc, 4
  br i1 %alpha, label %rgba, label %done
rgba:
  %s3 = getelementptr i8, ptr %src, i64 3
  %d3 = getelementptr i8, ptr %dst, i64 3
  %a = load i8, ptr %s3, align 1
  store i8 %a, ptr %d3, align 1
  br label %done
done:
  ret void
}

; Palette indices, direct BGR[A], and grayscale use the same RLE stream.
define internal i32 @read_tga(ptr %buf, i64 %len, ptr %img) nounwind {
entry:
  %header = icmp uge i64 %len, 18
  br i1 %header, label %parse, label %fail
parse:
  %p1 = getelementptr i8, ptr %buf, i64 1
  %p2 = getelementptr i8, ptr %buf, i64 2
  %p3 = getelementptr i8, ptr %buf, i64 3
  %p5 = getelementptr i8, ptr %buf, i64 5
  %p7 = getelementptr i8, ptr %buf, i64 7
  %p12 = getelementptr i8, ptr %buf, i64 12
  %p14 = getelementptr i8, ptr %buf, i64 14
  %p16 = getelementptr i8, ptr %buf, i64 16
  %p17 = getelementptr i8, ptr %buf, i64 17
  %id = load i8, ptr %buf, align 1
  %map = load i8, ptr %p1, align 1
  %kind = load i8, ptr %p2, align 1
  %pal.first = load i16, ptr %p3, align 1
  %pal.count = load i16, ptr %p5, align 1
  %pal.bits = load i8, ptr %p7, align 1
  %w16 = load i16, ptr %p12, align 1
  %h16 = load i16, ptr %p14, align 1
  %bits = load i8, ptr %p16, align 1
  %origin = load i8, ptr %p17, align 1
  %w.ok = icmp ne i16 %w16, 0
  %h.ok = icmp ne i16 %h16, 0
  %dims = and i1 %w.ok, %h.ok
  %map.ok = icmp ule i8 %map, 1
  %kind.ok = icmp ule i8 %kind, 11
  %base = and i8 %kind, 7
  %type = sub i8 %base, 1
  %base.ok = icmp ult i8 %type, 3
  %valid.map = and i1 %dims, %map.ok
  %valid.kind = and i1 %kind.ok, %base.ok
  %basic = and i1 %valid.map, %valid.kind
  br i1 %basic, label %format, label %fail
format:
  %indexed = icmp eq i8 %base, 1
  %direct = icmp eq i8 %base, 2
  %gray = icmp eq i8 %base, 3
  %has.map = icmp eq i8 %map, 1
  %entries = icmp ne i16 %pal.count, 0
  %palette.ok = and i1 %has.map, %entries
  %source.ok = select i1 %indexed, i1 %palette.ok, i1 true
  %eight = icmp eq i8 %bits, 8
  %sixteen = icmp eq i8 %bits, 16
  %simple = or i1 %eight, %sixteen
  %input.ok = or i1 %direct, %simple
  %effective = select i1 %indexed, i8 %pal.bits, i8 %bits
  %packed = sub i8 %effective, 15
  %narrow = icmp ult i8 %packed, 2
  %rgb = icmp eq i8 %effective, 24
  %rgba = icmp eq i8 %effective, 32
  %wide = or i1 %rgb, %rgba
  %supported.color = or i1 %narrow, %wide
  %channels.ok = or i1 %gray, %supported.color
  %data.ok = and i1 %input.ok, %source.ok
  %valid = and i1 %channels.ok, %data.ok
  br i1 %valid, label %size, label %fail
size:
  %w = zext i16 %w16 to i64
  %h = zext i16 %h16 to i64
  %npix = mul i64 %w, %h
  %pal.n = zext i16 %pal.count to i64
  %pbits = zext i8 %pal.bits to i64
  %pceil = add i64 %pbits, 7
  %pal.step = lshr i64 %pceil, 3
  %pal.bytes = mul i64 %pal.n, %pal.step
  %skip = select i1 %has.map, i64 %pal.bytes, i64 0
  %id.len = zext i8 %id to i64
  %pal.off = add i64 %id.len, 18
  %palette = getelementptr i8, ptr %buf, i64 %pal.off
  %data = add i64 %pal.off, %skip
  %src.bits = zext i8 %bits to i64
  %src.ceil = add i64 %src.bits, 7
  %step = lshr i64 %src.ceil, 3
  %rle = icmp uge i8 %kind, 9
  %raw.bytes = mul i64 %npix, %step
  %rounded = add i64 %npix, 127
  %packets = lshr i64 %rounded, 7
  %packet.min = add i64 %step, 1
  %rle.min = mul i64 %packets, %packet.min
  %bytes = select i1 %rle, i64 %rle.min, i64 %raw.bytes
  %minimum = add i64 %data, %bytes
  %fits = icmp ule i64 %minimum, %len
  br i1 %fits, label %allocate, label %fail
allocate:
  %attributes = and i8 %origin, 15
  %has.a = icmp ne i8 %attributes, 0
  %ya = and i1 %sixteen, %has.a
  %mono = select i1 %ya, i32 2, i32 1
  %color = select i1 %rgba, i32 4, i32 3
  %nc = select i1 %gray, i32 %mono, i32 %color
  %width = zext i16 %w16 to i32
  %height = zext i16 %h16 to i32
  %code = call i32 @lml_img_init(ptr %img, i32 %width, i32 %height, i32 %nc, i32 0, i32 1)
  %made = icmp ne i32 %code, 0
  br i1 %made, label %init, label %fail
init:
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %px = load ptr, ptr %pp, align 8
  %row.flip = and i8 %origin, 32
  %col.flip = and i8 %origin, 16
  %top = icmp ne i8 %row.flip, 0
  %right = icmp ne i8 %col.flip, 0
  %max.x = sub i64 %w, 1
  %max.y = sub i64 %h, 1
  %channels = zext i32 %nc to i64
  %depth = zext i8 %effective to i32
  br label %packet
packet:
  %pos = phi i64 [ %data, %init ], [ %end, %advance ]
  %written = phi i64 [ 0, %init ], [ %after, %advance ]
  %room = icmp ult i64 %pos, %len
  br i1 %room, label %check, label %abort
check:
  %header.ptr = getelementptr i8, ptr %buf, i64 %pos
  %value = load i8, ptr %header.ptr, align 1
  %tag = select i1 %rle, i8 %value, i8 0
  %length = and i8 %tag, 127
  %length64 = zext i8 %length to i64
  %run = add i64 %length64, 1
  %repeated = icmp slt i8 %tag, 0
  %n = select i1 %repeated, i64 1, i64 %run
  %amount = mul i64 %step, %n
  %prefix = zext i1 %rle to i64
  %first = add i64 %pos, %prefix
  %end = add i64 %first, %amount
  %after = add i64 %written, %run
  %file.ok = icmp ule i64 %end, %len
  %run.ok = icmp ule i64 %after, %npix
  %in.bounds = and i1 %file.ok, %run.ok
  br i1 %in.bounds, label %output, label %abort
output:
  %i = phi i64 [ %written, %check ], [ %next, %store ]
  %ix = urem i64 %i, %w
  %iy = udiv i64 %i, %w
  %rx = sub i64 %max.x, %ix
  %ry = sub i64 %max.y, %iy
  %x = select i1 %right, i64 %rx, i64 %ix
  %y = select i1 %top, i64 %iy, i64 %ry
  %row = mul i64 %y, %w
  %pixel = add i64 %row, %x
  %off = mul i64 %pixel, %channels
  %dst = getelementptr i8, ptr %px, i64 %off
  %k = sub i64 %i, %written
  %relative = mul i64 %k, %step
  %delta = select i1 %repeated, i64 0, i64 %relative
  %from = add i64 %first, %delta
  %ptr = getelementptr i8, ptr %buf, i64 %from
  br i1 %indexed, label %index, label %store
index:
  br i1 %eight, label %narrow.id, label %wide.id
narrow.id:
  %byte = load i8, ptr %ptr, align 1
  %id8 = zext i8 %byte to i32
  br label %lookup
wide.id:
  %word = load i16, ptr %ptr, align 1
  %id16 = zext i16 %word to i32
  br label %lookup
lookup:
  %idx = phi i32 [ %id8, %narrow.id ], [ %id16, %wide.id ]
  %origin.id = zext i16 %pal.first to i32
  %entry.id = sub i32 %idx, %origin.id
  %slot = zext i32 %entry.id to i64
  %available = icmp ult i64 %slot, %pal.n
  %pal.index = mul i64 %slot, %pal.step
  %mapped = getelementptr i8, ptr %palette, i64 %pal.index
  br i1 %available, label %store, label %abort
store:
  %src = phi ptr [ %ptr, %output ], [ %mapped, %lookup ]
  call void @tga_pixel(ptr %src, ptr %dst, i32 %depth, i32 %nc)
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %after
  br i1 %more, label %output, label %advance
advance:
  %remaining = icmp ult i64 %after, %npix
  br i1 %remaining, label %packet, label %done
done:
  ret i32 1
abort:
  call void @lml_img_free(ptr %img)
  br label %fail
fail:
  ret i32 0
}

; Paeth chooses left before above before corner on equal distances.
define internal i8 @predict(i8 %tag, i8 %left, i8 %up, i8 %corner) nounwind memory(none) {
entry:
  %a = zext i8 %left to i32
  %b = zext i8 %up to i32
  %c = zext i8 %corner to i32
  switch i8 %tag, label %paeth [ i8 1, label %sub
                                  i8 2, label %above
                                  i8 3, label %avg ]
sub:
  ret i8 %left
above:
  ret i8 %up
avg:
  %sum = add i32 %a, %b
  %half = lshr i32 %sum, 1
  %mean = trunc i32 %half to i8
  ret i8 %mean
paeth:
  %bc = sub i32 %b, %c
  %ac = sub i32 %a, %c
  %both = add i32 %bc, %ac
  %da = call i32 @llvm.abs.i32(i32 %bc, i1 false)
  %db = call i32 @llvm.abs.i32(i32 %ac, i1 false)
  %dc = call i32 @llvm.abs.i32(i32 %both, i1 false)
  %upper = icmp slt i32 %db, %da
  %min = select i1 %upper, i32 %db, i32 %da
  %near = select i1 %upper, i8 %up, i8 %left
  %diagonal = icmp slt i32 %dc, %min
  %pixel = select i1 %diagonal, i8 %corner, i8 %near
  ret i8 %pixel
}

define internal i1 @restore_row(ptr %row, ptr %last, i64 %bytes, i64 %stride, i8 %tag) nounwind memory(argmem: readwrite) {
entry:
  %valid = icmp ule i8 %tag, 4
  %raw = icmp eq i8 %tag, 0
  %bad = xor i1 %valid, true
  %skip = or i1 %bad, %raw
  %has.up = icmp ne ptr %last, null
  br i1 %skip, label %done, label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %write ]
  %has.left = icmp uge i64 %i, %stride
  %prev = sub i64 %i, %stride
  br i1 %has.left, label %left, label %check
left:
  %lp = getelementptr i8, ptr %row, i64 %prev
  %l = load i8, ptr %lp, align 1
  br label %check
check:
  %a = phi i8 [ %l, %left ], [ 0, %loop ]
  br i1 %has.up, label %up, label %write
up:
  %up.ptr = getelementptr i8, ptr %last, i64 %i
  %u = load i8, ptr %up.ptr, align 1
  br i1 %has.left, label %corner, label %write
corner:
  %cp = getelementptr i8, ptr %last, i64 %prev
  %d = load i8, ptr %cp, align 1
  br label %write
write:
  %b = phi i8 [ %u, %up ], [ %u, %corner ], [ 0, %check ]
  %c = phi i8 [ 0, %up ], [ %d, %corner ], [ 0, %check ]
  %pred = call i8 @predict(i8 %tag, i8 %a, i8 %b, i8 %c)
  %p = getelementptr i8, ptr %row, i64 %i
  %v = load i8, ptr %p, align 1
  %restored = add i8 %v, %pred
  store i8 %restored, ptr %p, align 1
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, %bytes
  br i1 %more, label %loop, label %done
done:
  ret i1 %valid
}

; LML decodes Gray+A to RGBA. Keep the original two channels, including
; for grayscale transparency keys, before the full-source alpha scan.
define internal void @compact_gray(ptr %img) nounwind memory(argmem: readwrite) {
entry:
  %np = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %nc = load i32, ptr %np, align 4
  %expanded = icmp eq i32 %nc, 4
  br i1 %expanded, label %setup, label %done
setup:
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %bp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 7
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %px = load ptr, ptr %pp, align 8
  %bytes = load i64, ptr %bp, align 8
  %fmt = load i32, ptr %fp, align 4
  %half = icmp eq i32 %fmt, 1
  %stride = select i1 %half, i64 2, i64 1
  %size = lshr i64 %bytes, 1
  %pair = shl i64 %stride, 1
  %last = mul i64 %stride, 3
  br label %loop
loop:
  %i = phi i64 [ 0, %setup ], [ %next, %advance ]
  %src.off = shl i64 %i, 1
  %in = getelementptr i8, ptr %px, i64 %src.off
  %in.a = getelementptr i8, ptr %in, i64 %last
  %out = getelementptr i8, ptr %px, i64 %i
  %out.a = getelementptr i8, ptr %out, i64 %stride
  br i1 %half, label %wide, label %byte
wide:
  %h = load i16, ptr %in, align 2
  %ha = load i16, ptr %in.a, align 2
  store i16 %h, ptr %out, align 2
  store i16 %ha, ptr %out.a, align 2
  br label %advance
byte:
  %y = load i8, ptr %in, align 1
  %a = load i8, ptr %in.a, align 1
  store i8 %y, ptr %out, align 1
  store i8 %a, ptr %out.a, align 1
  br label %advance
advance:
  %next = add i64 %i, %pair
  %more = icmp ult i64 %next, %size
  br i1 %more, label %loop, label %publish
publish:
  store i32 2, ptr %np, align 4
  store i64 %size, ptr %bp, align 8
  br label %done
done:
  ret void
}

; Seven Adam7 passes followed by the non-interlaced grid.
@grid = private unnamed_addr constant [8 x [4 x i8]] [
  [4 x i8] [i8 0, i8 0, i8 8, i8 8],
  [4 x i8] [i8 4, i8 0, i8 8, i8 8],
  [4 x i8] [i8 0, i8 4, i8 4, i8 8],
  [4 x i8] [i8 2, i8 0, i8 4, i8 4],
  [4 x i8] [i8 0, i8 2, i8 2, i8 4],
  [4 x i8] [i8 1, i8 0, i8 2, i8 2],
  [4 x i8] [i8 0, i8 1, i8 1, i8 2],
  [4 x i8] [i8 0, i8 0, i8 1, i8 1]
], align 8

; Renderer precision
declare float @pbrt_cpu_powf(float, float) nounwind memory(none)

define internal i16 @channel16(i32 %sample, i1 %linear, float %gamma) nounwind memory(none) {
entry:
  %v = uitofp i32 %sample to float
  %unit = fdiv float %v, 65535.0
  %has.gamma = fcmp ogt float %gamma, 0.0
  %color = xor i1 %linear, true
  %custom = and i1 %color, %has.gamma
  br i1 %custom, label %pow, label %standard
pow:
  %power = call float @pbrt_cpu_powf(float %unit, float %gamma)
  br label %store
standard:
  br label %store
store:
  %x = phi float [ %power, %pow ], [ %unit, %standard ]
  %srgb = phi i1 [ false, %pow ], [ %color, %standard ]
  %h = call i16 @pack16(float %x, i1 %srgb)
  ret i16 %h
}

; Revisit the validated 16-bit samples before half rounding. RGB/gray
; transparency keys already have an exact 0/1 alpha from the decoder.
define internal i1 @write_png16(ptr %raw, i64 %length, ptr %img, i8 %color, i1 %interlaced, i1 %linear, ptr %options) nounwind {
entry:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %np = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %wi = load i32, ptr %img, align 4
  %hi = load i32, ptr %hp, align 4
  %ci = load i32, ptr %np, align 4
  %px = load ptr, ptr %pp, align 8
  %w = zext i32 %wi to i64
  %h = zext i32 %hi to i64
  %nc = zext i32 %ci to i64
  %gamma = load float, ptr %options, align 4
  %flag = getelementptr i8, ptr %options, i64 8
  %rgb.bit = and i8 %color, 2
  %a.bit = and i8 %color, 4
  %gray = icmp eq i8 %rgb.bit, 0
  %alpha = icmp ne i8 %a.bit, 0
  %nch = select i1 %gray, i64 1, i64 3
  %a = zext i1 %alpha to i64
  %source.nc = add i64 %nch, %a
  %step = shl i64 %source.nc, 1
  %aoff = sub i64 %nc, 1
  %enough = icmp uge i64 %nc, %source.nc
  %first = select i1 %interlaced, i32 0, i32 7
  %end = select i1 %interlaced, i32 7, i32 8
  br i1 %enough, label %pass, label %fail
pass:
  %i = phi i32 [ %first, %entry ], [ %next, %advance ]
  %pos = phi i64 [ 0, %entry ], [ %consumed, %advance ]
  %p = getelementptr [8 x [4 x i8]], ptr @grid, i64 0, i32 %i
  %py = getelementptr i8, ptr %p, i64 1
  %psx = getelementptr i8, ptr %p, i64 2
  %psy = getelementptr i8, ptr %p, i64 3
  %gx = load i8, ptr %p, align 1
  %gy = load i8, ptr %py, align 1
  %gsx = load i8, ptr %psx, align 1
  %gsy = load i8, ptr %psy, align 1
  %x0 = zext i8 %gx to i64
  %y0 = zext i8 %gy to i64
  %dx = zext i8 %gsx to i64
  %dy = zext i8 %gsy to i64
  %wx = icmp ult i64 %x0, %w
  %hy = icmp ult i64 %y0, %h
  %active = and i1 %wx, %hy
  br i1 %active, label %size, label %advance
size:
  %cols = sub i64 %w, %x0
  %ceil = add i64 %cols, %dx
  %limit = sub i64 %ceil, 1
  %samples = udiv i64 %limit, %dx
  %bytes = mul i64 %samples, %step
  br label %row
row:
  %y = phi i64 [ %y0, %size ], [ %yn, %end.row ]
  %offset = phi i64 [ %pos, %size ], [ %after, %end.row ]
  %prev = phi ptr [ null, %size ], [ %scanline, %end.row ]
  %data = add i64 %offset, 1
  %after = add i64 %data, %bytes
  %fits = icmp ule i64 %after, %length
  br i1 %fits, label %unfilter, label %fail
unfilter:
  %tp = getelementptr i8, ptr %raw, i64 %offset
  %tag = load i8, ptr %tp, align 1
  %scanline = getelementptr i8, ptr %tp, i64 1
  %valid = call i1 @restore_row(ptr %scanline, ptr %prev, i64 %bytes, i64 %step, i8 %tag)
  %row.pos = mul i64 %y, %w
  br i1 %valid, label %pixel, label %fail
pixel:
  %x = phi i64 [ %x0, %unfilter ], [ %xn, %end.pixel ]
  %src = phi ptr [ %scanline, %unfilter ], [ %sn, %end.pixel ]
  %index = add i64 %row.pos, %x
  %dest = mul i64 %index, %nc
  %dst = getelementptr i16, ptr %px, i64 %dest
  br label %channel
channel:
  %c = phi i64 [ 0, %pixel ], [ %cn, %channel ]
  %sp = getelementptr i16, ptr %src, i64 %c
  %dp = getelementptr i16, ptr %dst, i64 %c
  %sample = call i32 @be16(ptr %sp)
  %half = call i16 @channel16(i32 %sample, i1 %linear, float %gamma)
  store i16 %half, ptr %dp, align 2
  %cn = add i64 %c, 1
  %cmore = icmp ult i64 %cn, %nch
  br i1 %cmore, label %channel, label %layout
layout:
  %multi = icmp uge i64 %nc, 3
  %copy = and i1 %gray, %multi
  br i1 %copy, label %replicate, label %opacity
replicate:
  %green = getelementptr i16, ptr %dst, i64 1
  %blue = getelementptr i16, ptr %dst, i64 2
  store i16 %half, ptr %green, align 2
  store i16 %half, ptr %blue, align 2
  br label %opacity
opacity:
  br i1 %alpha, label %read.a, label %end.pixel
read.a:
  %ap = getelementptr i16, ptr %src, i64 %nch
  %ad = getelementptr i16, ptr %dst, i64 %aoff
  %av = call i32 @be16(ptr %ap)
  %ha = call i16 @channel16(i32 %av, i1 true, float 0.0)
  store i16 %ha, ptr %ad, align 2
  %opaque = icmp eq i32 %av, 65535
  br i1 %opaque, label %end.pixel, label %mark
mark:
  store i32 1, ptr %flag, align 4
  br label %end.pixel
end.pixel:
  %sn = getelementptr i8, ptr %src, i64 %step
  %xn = add i64 %x, %dx
  %xmore = icmp ult i64 %xn, %w
  br i1 %xmore, label %pixel, label %end.row
end.row:
  %yn = add i64 %y, %dy
  %ymore = icmp ult i64 %yn, %h
  br i1 %ymore, label %row, label %advance
advance:
  %consumed = phi i64 [ %pos, %pass ], [ %after, %end.row ]
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %end
  br i1 %more, label %pass, label %done
done:
  %exact = icmp eq i64 %consumed, %length
  ret i1 %exact
fail:
  ret i1 false
}

define internal i1 @png16(ptr %buf, i64 %len, ptr %img, i8 %color, i1 %linear, ptr %options) nounwind {
entry:
  %actual = alloca i64, align 8
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %fmt = load i32, ptr %fp, align 4
  %half = icmp eq i32 %fmt, 1
  br i1 %half, label %allocate, label %fail
allocate:
  %data = call ptr @lml_alloc(i64 %len)
  %allocated = icmp ne ptr %data, null
  br i1 %allocated, label %chunk, label %fail
chunk:
  %pos = phi i64 [ 8, %allocate ], [ %next, %advance ]
  %size = phi i64 [ 0, %allocate ], [ %updated, %advance ]
  %available = sub i64 %len, %pos
  %header = icmp uge i64 %available, 12
  br i1 %header, label %inspect, label %inflate
inspect:
  %ptr = getelementptr i8, ptr %buf, i64 %pos
  %tag = getelementptr i8, ptr %ptr, i64 4
  %be = load i32, ptr %ptr, align 1
  %count = call i32 @llvm.bswap.i32(i32 %be)
  %n = zext i32 %count to i64
  %bytes = add i64 %n, 12
  %fits = icmp ule i64 %bytes, %available
  br i1 %fits, label %identify, label %abort
identify:
  %name = load i32, ptr %tag, align 1
  %idat = icmp eq i32 %name, 1413563465
  br i1 %idat, label %append, label %advance
append:
  %src = getelementptr i8, ptr %ptr, i64 8
  %dst = getelementptr i8, ptr %data, i64 %size
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %n, i1 false)
  %total = add i64 %size, %n
  br label %advance
advance:
  %updated = phi i64 [ %total, %append ], [ %size, %identify ]
  %next = add i64 %pos, %bytes
  br label %chunk
inflate:
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %bp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 7
  %hi = load i32, ptr %hp, align 4
  %h = zext i32 %hi to i64
  %extent = load i64, ptr %bp, align 8
  %tags = mul i64 %h, 7
  %limit = add i64 %extent, %tags
  %raw = call ptr @lml_alloc(i64 %limit)
  %room = icmp ne ptr %raw, null
  br i1 %room, label %decompress, label %abort
decompress:
  %status = call i32 @lml_zlib_decompress(ptr %data, i64 %size, ptr %raw, i64 %limit, ptr %actual)
  call void @lml_free(ptr %data)
  %made = icmp ne i32 %status, 0
  br i1 %made, label %read, label %release
read:
  %length = load i64, ptr %actual, align 8
  %ip = getelementptr i8, ptr %buf, i64 28
  %iv = load i8, ptr %ip, align 1
  %interlaced = icmp ne i8 %iv, 0
  %success = call i1 @write_png16(ptr %raw, i64 %length, ptr %img, i8 %color, i1 %interlaced, i1 %linear, ptr %options)
  br label %release
release:
  %result = phi i1 [ false, %decompress ], [ %success, %read ]
  call void @lml_free(ptr %raw)
  ret i1 %result
abort:
  call void @lml_free(ptr %data)
  br label %fail
fail:
  ret i1 false
}

; options points at a renderer Float gamma plus an i32 source-alpha flag at +8.
; QOI carries its own transfer, while TGA follows the sRGB loader.
define dso_local i32 @pbrt_texture_decode(ptr %buf, i64 %len, ptr %img, i32 %force, ptr %options, ptr %path) nounwind {
entry:
  %defaults = alloca [2 x i64], align 8
  %exists = icmp ne ptr %options, null
  %size = icmp sge i64 %len, 4
  br i1 %size, label %extension, label %fail
extension:
  %n = call i32 @lml_str_len(ptr %path)
  %long = icmp sge i32 %n, 4
  br i1 %long, label %type, label %codec
type:
  %offset = sub i32 %n, 4
  %suffix = getelementptr i8, ptr %path, i32 %offset
  %istga = call i32 @lml_str_eq_ascii_icase(ptr %suffix, ptr @tga)
  %tga.file = icmp ne i32 %istga, 0
  br i1 %tga.file, label %tga.options, label %codec
tga.options:
  br i1 %exists, label %tga.clear, label %read
tga.clear:
  store float 0.0, ptr %options, align 4
  br label %read
read:
  %t = call i32 @read_tga(ptr %buf, i64 %len, ptr %img)
  ret i32 %t
codec:
  %kind = load i32, ptr %buf, align 1
  %qoi = icmp eq i32 %kind, 1718185841
  %native = and i1 %qoi, %exists
  %mode = select i1 %native, i32 0, i32 %force
  %r = call i32 @lml_img_decode_with_flags(ptr %buf, i64 %len, ptr %img, i32 %mode)
  %success = icmp ne i32 %r, 0
  br i1 %success, label %metadata, label %done
metadata:
  br i1 %native, label %clear, label %check.png
clear:
  store float 0.0, ptr %options, align 4
  br label %done
check.png:
  %png = icmp eq i32 %kind, 1196314761
  %ihdr = icmp sge i64 %len, 33
  %valid = and i1 %png, %ihdr
  br i1 %valid, label %decode.png, label %done
decode.png:
  %bp = getelementptr i8, ptr %buf, i64 24
  %cp = getelementptr i8, ptr %buf, i64 25
  %depth = load i8, ptr %bp, align 1
  %color = load i8, ptr %cp, align 1
  %wide = icmp eq i8 %depth, 16
  br i1 %wide, label %source, label %layout
source:
  %linear = icmp ne i32 %force, 0
  ; Image lights use the original PNG samples even without texture options.
  store [2 x i64] zeroinitializer, ptr %defaults, align 8
  %params = select i1 %exists, ptr %options, ptr %defaults
  %ok = call i1 @png16(ptr %buf, i64 %len, ptr %img, i8 %color, i1 %linear, ptr %params)
  br i1 %ok, label %layout, label %release
layout:
  %base = and i8 %color, 3
  %gray = icmp eq i8 %base, 0
  %pack = and i1 %gray, %exists
  br i1 %pack, label %compact, label %done
compact:
  call void @compact_gray(ptr %img)
  br label %done
done:
  ret i32 %r
release:
  call void @lml_img_free(ptr %img)
  br label %fail
fail:
  ret i32 0
}
