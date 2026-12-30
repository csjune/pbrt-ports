; SPDX-License-Identifier: Apache-2.0
; Locale-independent decimal scene tokens and decimal/hexadecimal CLI slices.
; A fixed-width entry point returns the destination bits, or -1 on failure.
; Decimal conversion keeps 800 significant digits and a sticky bit. Even the
; binary64 quarter-step at the first normal has at most 769 significant
; decimal digits. The largest denominator, 10^1123, fits in 128 32-bit limbs
; with room for the doubled remainder. A length word precedes each integer.

declare i64 @llvm.ctlz.i64(i64, i1 immarg)
declare i64 @llvm.smax.i64(i64, i64)

define internal void @num_mul_add(ptr captures(none) %a, i32 %factor, i32 %digit) nounwind {
entry:
  %n = load i32, ptr %a, align 4
  %m = zext i32 %factor to i64
  %initial = zext i32 %digit to i64
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %step ]
  %carry = phi i64 [ %initial, %entry ], [ %upper, %step ]
  %next = add i32 %i, 1
  %p = getelementptr i32, ptr %a, i32 %next
  %more = icmp ult i32 %i, %n
  br i1 %more, label %step, label %finish

step:
  %word = load i32, ptr %p, align 4
  %w = zext i32 %word to i64
  %product = mul i64 %w, %m
  %sum = add i64 %product, %carry
  %lower = trunc i64 %sum to i32
  %upper = lshr i64 %sum, 32
  store i32 %lower, ptr %p, align 4
  br label %loop

finish:
  %has_carry = icmp ne i64 %carry, 0
  br i1 %has_carry, label %append, label %done

append:
  %extra = trunc i64 %carry to i32
  store i32 %extra, ptr %p, align 4
  store i32 %next, ptr %a, align 4
  br label %done

done:
  ret void
}

define internal i1 @num_ge(ptr captures(none) %a, ptr captures(none) %b) nounwind memory(argmem: read) {
entry:
  %na = load i32, ptr %a, align 4
  %nb = load i32, ptr %b, align 4
  %eq = icmp eq i32 %na, %nb
  br i1 %eq, label %loop, label %lengths

lengths:
  %longer = icmp ugt i32 %na, %nb
  ret i1 %longer

loop:
  %i = phi i32 [ %na, %entry ], [ %prev, %step ]
  %done = icmp eq i32 %i, 0
  br i1 %done, label %equal, label %step

step:
  %pa = getelementptr i32, ptr %a, i32 %i
  %pb = getelementptr i32, ptr %b, i32 %i
  %x = load i32, ptr %pa, align 4
  %y = load i32, ptr %pb, align 4
  %same = icmp eq i32 %x, %y
  %prev = sub i32 %i, 1
  br i1 %same, label %loop, label %different

different:
  %greater = icmp ugt i32 %x, %y
  ret i1 %greater

equal:
  ret i1 true
}

define internal void @num_subtract(ptr captures(none) %a, ptr captures(none) %b) nounwind {
entry:
  %na = load i32, ptr %a, align 4
  %nb = load i32, ptr %b, align 4
  br label %loop

loop:
  %i = phi i32 [ 1, %entry ], [ %next, %step ]
  %borrow = phi i64 [ 0, %entry ], [ %under, %step ]
  %more = icmp ule i32 %i, %na
  br i1 %more, label %check_b, label %trim

check_b:
  %present = icmp ule i32 %i, %nb
  br i1 %present, label %read_b, label %step

read_b:
  %pb = getelementptr i32, ptr %b, i32 %i
  %bv = load i32, ptr %pb, align 4
  br label %step

step:
  %v = phi i32 [ %bv, %read_b ], [ 0, %check_b ]
  %pa = getelementptr i32, ptr %a, i32 %i
  %av = load i32, ptr %pa, align 4
  %x = zext i32 %av to i64
  %y = zext i32 %v to i64
  %d = sub i64 %x, %y
  %z = sub i64 %d, %borrow
  %under = lshr i64 %z, 63
  %low = trunc i64 %z to i32
  store i32 %low, ptr %pa, align 4
  %next = add i32 %i, 1
  br label %loop

trim:
  %n = phi i32 [ %na, %loop ], [ %prev, %top ]
  %zero = icmp eq i32 %n, 0
  br i1 %zero, label %finish, label %top

top:
  %p = getelementptr i32, ptr %a, i32 %n
  %w = load i32, ptr %p, align 4
  %empty = icmp eq i32 %w, 0
  %prev = sub i32 %n, 1
  br i1 %empty, label %trim, label %finish

finish:
  store i32 %n, ptr %a, align 4
  ret void
}

define internal i64 @num_limit(i1 %overflow, i1 %single, i1 %cli) nounwind memory(none) {
entry:
  %inf = select i1 %single, i64 2139095040, i64 9218868437227405312
  %value = select i1 %overflow, i64 %inf, i64 0
  %result = select i1 %cli, i64 -1, i64 %value
  ret i64 %result
}

; Round a nonzero significand times 2^exponent once. Discarded bits matter
; for the direction of a tie and for the CLI's inexact underflow check.
define internal i64 @num_pack(i64 %input, i64 %exponent, i1 %sticky, i1 %single, i1 %cli) nounwind memory(none) {
entry:
  %fraction = select i1 %single, i64 23, i64 52
  %bias = select i1 %single, i64 127, i64 1023
  %min_bit = select i1 %single, i64 -149, i64 -1074
  %left = call i64 @llvm.ctlz.i64(i64 %input, i1 true)
  %sig = shl i64 %input, %left
  %scale = sub i64 %exponent, %left
  %leading = add i64 %scale, 63
  %min_half = sub i64 %min_bit, 1
  %tiny = icmp slt i64 %leading, %min_half
  %large = icmp sgt i64 %leading, %bias
  %limit = or i1 %tiny, %large
  br i1 %limit, label %outside, label %round

outside:
  %beyond = call i64 @num_limit(i1 %large, i1 %single, i1 %cli)
  ret i64 %beyond

round:
  %normal_shift = sub i64 63, %fraction
  %tiny_shift = sub i64 %min_bit, %scale
  %shift = call i64 @llvm.smax.i64(i64 %normal_shift, i64 %tiny_shift)
  %guard_pos = sub i64 %shift, 1
  %half = shl i64 1, %guard_pos
  %discard_all = icmp eq i64 %shift, 64
  %safe_shift = and i64 %shift, 63
  %higher = lshr i64 %sig, %safe_shift
  %whole = select i1 %discard_all, i64 0, i64 %higher
  %mask = sub i64 %half, 1
  %low = and i64 %sig, %mask
  %nonzero = icmp ne i64 %low, 0
  %tail = or i1 %sticky, %nonzero
  %guard_mask = and i64 %sig, %half
  %guard = icmp ne i64 %guard_mask, 0
  %odd = trunc i64 %whole to i1
  %higher_half = or i1 %tail, %odd
  %up = and i1 %guard, %higher_half
  %inc = zext i1 %up to i64
  %kept = add i64 %whole, %inc

  ; For the first normal, unrestricted exponent rounding reaches the
  ; normal range only within one quarter of a subnormal step.
  %min_normal = sub i64 1, %bias
  %subnormal = icmp slt i64 %leading, %min_normal
  %inexact = or i1 %tail, %guard
  %small = and i1 %subnormal, %inexact
  %unit = shl i64 1, %fraction
  %rounded_normal = icmp eq i64 %kept, %unit
  %quarter = lshr i64 %half, 1
  %quarter_mask = and i64 %sig, %quarter
  %close = icmp ne i64 %quarter_mask, 0
  %exception = and i1 %rounded_normal, %close
  %underflow = select i1 %exception, i1 false, i1 %small
  %field_normal = sub i64 %leading, %min_normal
  %field = select i1 %subnormal, i64 0, i64 %field_normal
  %exponent_field = shl i64 %field, %fraction
  %encoded = add i64 %exponent_field, %kept
  %inf = select i1 %single, i64 2139095040, i64 9218868437227405312
  %overflow = icmp uge i64 %encoded, %inf
  %range = or i1 %underflow, %overflow
  %reject = and i1 %cli, %range
  %result = select i1 %reject, i64 -1, i64 %encoded
  ret i64 %result
}

; Form the exact decimal rational. Align its numerator just below the
; denominator, then recover at most 64 significant bits by long division.
define internal i64 @num_decimal(ptr captures(none) %first, i32 %digits, i64 %e, i1 %sticky, i1 %single, i1 %cli) nounwind {
entry:
  %a = alloca [129 x i32], align 4
  %b = alloca [129 x i32], align 4
  %nd = zext i32 %digits to i64
  %order = add i64 %e, %nd
  %tiny = icmp slt i64 %order, -323
  %large = icmp sgt i64 %order, 309
  %limit = or i1 %tiny, %large
  br i1 %limit, label %outside, label %init

outside:
  %beyond = call i64 @num_limit(i1 %large, i1 %single, i1 %cli)
  ret i64 %beyond

init:
  store i32 0, ptr %a, align 4
  store i32 1, ptr %b, align 4
  %b0 = getelementptr i32, ptr %b, i32 1
  store i32 1, ptr %b0, align 4
  br label %read

read:
  %p = phi ptr [ %first, %init ], [ %next, %read ], [ %next, %digit ]
  %n = phi i32 [ %digits, %init ], [ %n, %read ], [ %remaining, %digit ]
  %c = load i8, ptr %p, align 1
  %point = icmp eq i8 %c, 46
  %next = getelementptr i8, ptr %p, i64 1
  br i1 %point, label %read, label %digit

digit:
  %d8 = sub i8 %c, 48
  %d = zext i8 %d8 to i32
  call void @num_mul_add(ptr %a, i32 10, i32 %d)
  %remaining = sub i32 %n, 1
  %more = icmp ne i32 %remaining, 0
  br i1 %more, label %read, label %scale

scale:
  %neg = icmp slt i64 %e, 0
  %scaled = select i1 %neg, ptr %b, ptr %a
  %negative_e = sub i64 0, %e
  %count = select i1 %neg, i64 %negative_e, i64 %e
  br label %scale_loop

scale_loop:
  %k = phi i64 [ %count, %scale ], [ %k_next, %times_ten ]
  %active = icmp ne i64 %k, 0
  br i1 %active, label %times_ten, label %align_d

times_ten:
  %chunk = icmp uge i64 %k, 9
  %factor = select i1 %chunk, i32 1000000000, i32 10
  %dec = select i1 %chunk, i64 9, i64 1
  call void @num_mul_add(ptr %scaled, i32 %factor, i32 0)
  %k_next = sub i64 %k, %dec
  br label %scale_loop

align_d:
  %ed = phi i64 [ 0, %scale_loop ], [ %ed_next, %shift_d ]
  %ge = call i1 @num_ge(ptr %a, ptr %b)
  br i1 %ge, label %shift_d, label %align_n

shift_d:
  %na = load i32, ptr %a, align 4
  %nb = load i32, ptr %b, align 4
  %plus = add i32 %nb, 1
  %wide = icmp ult i32 %plus, %na
  %step = select i1 %wide, i64 31, i64 1
  %mul = select i1 %wide, i32 -2147483648, i32 2
  call void @num_mul_add(ptr %b, i32 %mul, i32 0)
  %ed_next = add i64 %ed, %step
  br label %align_d

align_n:
  %en = phi i64 [ %ed, %align_d ], [ %en_next, %shift_n ]
  %an = load i32, ptr %a, align 4
  %bn = load i32, ptr %b, align 4
  %plus_one = add i32 %an, 1
  %short = icmp ult i32 %plus_one, %bn
  br i1 %short, label %shift_n, label %divide

shift_n:
  call void @num_mul_add(ptr %a, i32 -2147483648, i32 0)
  %en_next = sub i64 %en, 31
  br label %align_n

divide:
  %sig = phi i64 [ 0, %align_n ], [ %sig_next, %advance ]
  %exp = phi i64 [ %en, %align_n ], [ %exp_next, %advance ]
  %alen = load i32, ptr %a, align 4
  %residue = icmp ne i32 %alen, 0
  %room = icmp sge i64 %sig, 0
  %again = and i1 %room, %residue
  br i1 %again, label %extract, label %finish

extract:
  call void @num_mul_add(ptr %a, i32 2, i32 0)
  %one = call i1 @num_ge(ptr %a, ptr %b)
  br i1 %one, label %subtract, label %advance

subtract:
  call void @num_subtract(ptr %a, ptr %b)
  br label %advance

advance:
  %bit = zext i1 %one to i64
  %shifted = shl i64 %sig, 1
  %sig_next = or i64 %shifted, %bit
  %exp_next = sub i64 %exp, 1
  br label %divide

finish:
  %tail = or i1 %sticky, %residue
  %result = call i64 @num_pack(i64 %sig, i64 %exp, i1 %tail, i1 %single, i1 %cli)
  ret i64 %result
}

; Slices do not require a terminator. A zero outside the slice ends a
; scan, while the final length comparison rejects any embedded NUL.
define internal i8 @num_byte(ptr captures(none) %s, i64 %len, i64 %i) nounwind alwaysinline memory(argmem: read) {
entry:
  %present = icmp ult i64 %i, %len
  br i1 %present, label %read, label %end

read:
  %p = getelementptr i8, ptr %s, i64 %i
  %c = load i8, ptr %p, align 1
  ret i8 %c

end:
  ret i8 0
}

define dso_local i64 @pbrt_number_bits(ptr captures(none) %s, i64 %len, i1 %single, i1 %cli) nounwind {
entry:
  %null = icmp eq ptr %s, null
  %empty = icmp sle i64 %len, 0
  %invalid = or i1 %null, %empty
  br i1 %invalid, label %fail, label %space

space:
  %start = phi i64 [ 0, %entry ], [ %after, %space ]
  %sign = call i8 @num_byte(ptr %s, i64 %len, i64 %start)
  %blank = icmp eq i8 %sign, 32
  %offset = sub i8 %sign, 9
  %tab = icmp ult i8 %offset, 5
  %ws = or i1 %blank, %tab
  %skip = and i1 %cli, %ws
  %after = add i64 %start, 1
  br i1 %skip, label %space, label %prefix

prefix:
  %neg = icmp eq i8 %sign, 45
  %pos = icmp eq i8 %sign, 43
  %signed = or i1 %neg, %pos
  %p = select i1 %signed, i64 %after, i64 %start
  %p1 = add i64 %p, 1
  %first_char = call i8 @num_byte(ptr %s, i64 %len, i64 %p)
  %second_char = call i8 @num_byte(ptr %s, i64 %len, i64 %p1)
  %prefix_zero = icmp eq i8 %first_char, 48
  %lower_second = or i8 %second_char, 32
  %prefix_x = icmp eq i8 %lower_second, 120
  %is_hex = and i1 %prefix_zero, %prefix_x
  %hex = and i1 %cli, %is_hex
  %p2 = add i64 %p, 2
  %begin = select i1 %hex, i64 %p2, i64 %p
  %step = select i1 %hex, i64 4, i64 1
  %marker = select i1 %hex, i8 112, i8 101
  br label %scan

scan:
  %i = phi i64 [ %begin, %prefix ], [ %next, %point ], [ %next, %digit ]
  %first = phi i64 [ -1, %prefix ], [ %first, %point ], [ %new_first, %digit ]
  %any = phi i1 [ false, %prefix ], [ %any, %point ], [ true, %digit ]
  %fraction = phi i1 [ false, %prefix ], [ true, %point ], [ %fraction, %digit ]
  %sticky = phi i1 [ false, %prefix ], [ %sticky, %point ], [ %new_sticky, %digit ]
  %digits = phi i32 [ 0, %prefix ], [ %digits, %point ], [ %new_digits, %digit ]
  %e = phi i64 [ 0, %prefix ], [ %e, %point ], [ %new_e, %digit ]
  %sig = phi i64 [ 0, %prefix ], [ %sig, %point ], [ %new_sig, %digit ]
  %c = call i8 @num_byte(ptr %s, i64 %len, i64 %i)
  %next = add i64 %i, 1
  %dot = icmp eq i8 %c, 46
  %new_dot = select i1 %fraction, i1 false, i1 %dot
  br i1 %new_dot, label %point, label %classify

point:
  br label %scan

classify:
  %dec = sub i8 %c, 48
  %numeric = icmp ult i8 %dec, 10
  %lower = or i8 %c, 32
  %letter = sub i8 %lower, 97
  %a_to_f = icmp ult i8 %letter, 6
  %hex_digit = and i1 %hex, %a_to_f
  %valid = or i1 %numeric, %hex_digit
  br i1 %valid, label %digit, label %exp_check

digit:
  %alpha = add i8 %letter, 10
  %d = select i1 %numeric, i8 %dec, i8 %alpha
  %nonzero = icmp ne i8 %d, 0
  %started = icmp ne i64 %first, -1
  %significant = or i1 %started, %nonzero
  %candidate = select i1 %nonzero, i64 %i, i64 -1
  %new_first = select i1 %started, i64 %first, i64 %candidate
  %room_hex = icmp ult i64 %sig, 1152921504606846976
  %room_dec = icmp ult i32 %digits, 800
  %room = select i1 %hex, i1 %room_hex, i1 %room_dec
  %keep = and i1 %significant, %room
  %discard = select i1 %room, i1 false, i1 %significant
  %discard_one = and i1 %discard, %nonzero
  %new_sticky = or i1 %sticky, %discard_one
  %down = select i1 %fraction, i64 %step, i64 0
  %up = select i1 %discard, i64 %step, i64 0
  %delta = sub i64 %up, %down
  %new_e = add i64 %e, %delta
  %save_decimal = select i1 %hex, i1 false, i1 %keep
  %increment = zext i1 %save_decimal to i32
  %new_digits = add i32 %digits, %increment
  %save_hex = and i1 %hex, %keep
  %nibble = zext i8 %d to i64
  %shifted = shl i64 %sig, 4
  %appended = or i64 %shifted, %nibble
  %new_sig = select i1 %save_hex, i64 %appended, i64 %sig
  br label %scan

exp_check:
  %has_exp = icmp eq i8 %lower, %marker
  %consume = and i1 %any, %has_exp
  br i1 %consume, label %exp_sign, label %end_check

exp_sign:
  %ch = call i8 @num_byte(ptr %s, i64 %len, i64 %next)
  %eneg = icmp eq i8 %ch, 45
  %epos = icmp eq i8 %ch, 43
  %has_sign = or i1 %eneg, %epos
  %plus_one = add i64 %next, 1
  %exp_start = select i1 %has_sign, i64 %plus_one, i64 %next
  br label %exp_loop

exp_loop:
  %j = phi i64 [ %exp_start, %exp_sign ], [ %j_next, %exp_digit ]
  %power = phi i64 [ 0, %exp_sign ], [ %updated, %exp_digit ]
  %ch_exp = call i8 @num_byte(ptr %s, i64 %len, i64 %j)
  %exp_d = sub i8 %ch_exp, 48
  %is_digit = icmp ult i8 %exp_d, 10
  br i1 %is_digit, label %exp_digit, label %exp_end

exp_digit:
  ; Saturate only beyond any possible cancellation by the mantissa.
  %small = icmp ult i64 %power, 36028797018963968
  %ten = mul i64 %power, 10
  %unit = zext i8 %exp_d to i64
  %combined = add i64 %ten, %unit
  %updated = select i1 %small, i64 %combined, i64 %power
  %j_next = add i64 %j, 1
  br label %exp_loop

exp_end:
  %has_digits = icmp ne i64 %j, %exp_start
  %negative_power = sub i64 0, %power
  %exp_value = select i1 %eneg, i64 %negative_power, i64 %power
  %adjusted = add i64 %e, %exp_value
  br label %end_check

end_check:
  %last = phi i64 [ %i, %exp_check ], [ %j, %exp_end ]
  %ok = phi i1 [ %any, %exp_check ], [ %has_digits, %exp_end ]
  %exponent = phi i64 [ %e, %exp_check ], [ %adjusted, %exp_end ]
  %full = icmp eq i64 %last, %len
  %correct = and i1 %ok, %full
  br i1 %correct, label %convert, label %fail

convert:
  %zero = icmp eq i64 %first, -1
  br i1 %zero, label %finish, label %nonzero_arg

nonzero_arg:
  br i1 %hex, label %hexadecimal, label %decimal

hexadecimal:
  %hx = call i64 @num_pack(i64 %sig, i64 %exponent, i1 %sticky, i1 %single, i1 %cli)
  br label %finish

decimal:
  %ptr = getelementptr i8, ptr %s, i64 %first
  %dv = call i64 @num_decimal(ptr %ptr, i32 %digits, i64 %exponent, i1 %sticky, i1 %single, i1 %cli)
  br label %finish

finish:
  %magnitude = phi i64 [ 0, %convert ], [ %hx, %hexadecimal ], [ %dv, %decimal ]
  %mask = select i1 %single, i64 2147483648, i64 -9223372036854775808
  %sign_bit = select i1 %neg, i64 %mask, i64 0
  %result = or i64 %magnitude, %sign_bit
  ret i64 %result

fail:
  ret i64 -1
}

define dso_local i32 @pbrt_parse_number_f32(ptr captures(none) %s, i64 %len, i1 %cli, ptr captures(none) %out) nounwind {
entry:
  %bits = call i64 @pbrt_number_bits(ptr %s, i64 %len, i1 true, i1 %cli)
  %valid = icmp ne i64 %bits, -1
  br i1 %valid, label %write, label %fail

write:
  %narrow = trunc i64 %bits to i32
  store i32 %narrow, ptr %out, align 4
  ret i32 1

fail:
  ret i32 0
}

define dso_local i32 @pbrt_parse_number_f64(ptr captures(none) %s, i64 %len, i1 %cli, ptr captures(none) %out) nounwind {
entry:
  %bits = call i64 @pbrt_number_bits(ptr %s, i64 %len, i1 false, i1 %cli)
  %valid = icmp ne i64 %bits, -1
  br i1 %valid, label %write, label %fail

write:
  store i64 %bits, ptr %out, align 4
  ret i32 1

fail:
  ret i32 0
}

; Diagnostic estimates are nonnegative and smaller than 10. Emit their
; shortest round-tripping decimal into a 32-byte buffer. Use scientific
; notation below 1e-6, without leading zeros in the exponent. The maximal
; denominator is 2^1076 and each division step starts below ten times it.
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)

define internal void @num_small(ptr %dst, i64 %value) nounwind {
entry:
  %lo = trunc i64 %value to i32
  %h64 = lshr i64 %value, 32
  %hi = trunc i64 %h64 to i32
  %short = icmp eq i32 %hi, 0
  %len = select i1 %short, i32 1, i32 2
  %p0 = getelementptr i32, ptr %dst, i32 1
  %p1 = getelementptr i32, ptr %dst, i32 2
  store i32 %len, ptr %dst, align 4
  store i32 %lo, ptr %p0, align 4
  store i32 %hi, ptr %p1, align 4
  ret void
}

; Midpoints belong to the target value only for even significands.
define internal i1 @num_within(ptr %distance, ptr %margin, i1 %even) nounwind {
entry:
  %ge = call i1 @num_ge(ptr %margin, ptr %distance)
  %le = call i1 @num_ge(ptr %distance, ptr %margin)
  %strict = xor i1 %le, true
  %inclusive = or i1 %strict, %even
  %inside = and i1 %ge, %inclusive
  ret i1 %inside
}

define internal i32 @num_emit_digits(ptr %out, ptr %digits, i32 %count, i32 %power) nounwind {
entry:
  %scientific = icmp slt i32 %power, -6
  %integer = icmp eq i32 %power, 0
  %lead = or i1 %scientific, %integer
  %n = zext i32 %count to i64
  %neg = sub i32 0, %power
  br i1 %lead, label %leading, label %fraction
fraction:
  store i8 48, ptr %out, align 1
  %dot = getelementptr i8, ptr %out, i32 1
  store i8 46, ptr %dot, align 1
  %frac = getelementptr i8, ptr %out, i32 2
  %nz = sub i32 %neg, 1
  %nzero = zext i32 %nz to i64
  call void @llvm.memset.p0.i64(ptr %frac, i8 48, i64 %nzero, i1 false)
  %dst = getelementptr i8, ptr %frac, i64 %nzero
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %digits, i64 %n, i1 false)
  %sum = add i32 %count, %neg
  %len = add i32 %sum, 1
  ret i32 %len
leading:
  %first = load i8, ptr %digits, align 1
  store i8 %first, ptr %out, align 1
  %more = icmp ugt i32 %count, 1
  br i1 %more, label %tail, label %suffix
tail:
  %decimal = getelementptr i8, ptr %out, i32 1
  store i8 46, ptr %decimal, align 1
  %after = getelementptr i8, ptr %out, i32 2
  %next = getelementptr i8, ptr %digits, i32 1
  %remaining = sub i64 %n, 1
  call void @llvm.memcpy.p0.p0.i64(ptr %after, ptr %next, i64 %remaining, i1 false)
  %full = add i32 %count, 1
  br label %suffix
suffix:
  %used = phi i32 [ 1, %leading ], [ %full, %tail ]
  br i1 %scientific, label %exp, label %done
done:
  ret i32 %used
exp:
  %e = getelementptr i8, ptr %out, i32 %used
  %minus = getelementptr i8, ptr %e, i32 1
  store i8 101, ptr %e, align 1
  store i8 45, ptr %minus, align 1
  %large = icmp uge i32 %neg, 100
  %medium = icmp uge i32 %neg, 10
  %small_n = select i1 %medium, i32 2, i32 1
  %width = select i1 %large, i32 3, i32 %small_n
  %total = add i32 %used, %width
  %length = add i32 %total, 2
  br label %write
write:
  %v = phi i32 [ %neg, %exp ], [ %rest, %write ]
  %i = phi i32 [ %length, %exp ], [ %prev, %write ]
  %prev = sub i32 %i, 1
  %ptr = getelementptr i8, ptr %out, i32 %prev
  %last = urem i32 %v, 10
  %byte = trunc i32 %last to i8
  %ch = add i8 %byte, 48
  store i8 %ch, ptr %ptr, align 1
  %rest = udiv i32 %v, 10
  %end = icmp eq i32 %rest, 0
  br i1 %end, label %finish, label %write
finish:
  ret i32 %length
}

define dso_local i32 @pbrt_append_unit_decimal(ptr %out, double %value, i1 %single) nounwind {
entry:
  %rem = alloca [36 x i32], align 4
  %den = alloca [36 x i32], align 4
  %low = alloca [36 x i32], align 4
  %high = alloca [36 x i32], align 4
  %rest = alloca [36 x i32], align 4
  %digits = alloca [18 x i8], align 1
  %f = fptrunc double %value to float
  %f32 = bitcast float %f to i32
  %bits32 = zext i32 %f32 to i64
  %bits64 = bitcast double %value to i64
  %raw = select i1 %single, i64 %bits32, i64 %bits64
  %limit = select i1 %single, i64 1092616192, i64 4621819117588971520
  %valid = icmp ult i64 %raw, %limit
  br i1 %valid, label %check_zero, label %invalid
invalid:
  ret i32 0
check_zero:
  %zero = icmp eq i64 %raw, 0
  br i1 %zero, label %emit_zero, label %init
emit_zero:
  store i8 48, ptr %out, align 1
  ret i32 1
init:
  %bits = select i1 %single, i64 23, i64 52
  %hidden = shl i64 1, %bits
  %mask = sub i64 %hidden, 1
  %fraction = and i64 %raw, %mask
  %exp64 = lshr i64 %raw, %bits
  %exponent = trunc i64 %exp64 to i32
  %subnormal = icmp eq i32 %exponent, 0
  %normal = or i64 %fraction, %hidden
  %m = select i1 %subnormal, i64 %fraction, i64 %normal
  %quad = shl i64 %m, 2
  %e = select i1 %subnormal, i32 1, i32 %exponent
  %bias = select i1 %single, i32 152, i32 1077
  %shift = sub i32 %bias, %e
  %bit = and i32 %shift, 31
  %limb = lshr i32 %shift, 5
  %len = add i32 %limb, 1
  %unit = shl i32 1, %bit
  %dp = getelementptr i32, ptr %den, i32 %len
  call void @llvm.memset.p0.i64(ptr %den, i8 0, i64 144, i1 false)
  store i32 %len, ptr %den, align 4
  store i32 %unit, ptr %dp, align 4
  %power_two = icmp eq i64 %fraction, 0
  %above_min = icmp ugt i32 %exponent, 1
  %asymmetric = and i1 %power_two, %above_min
  %lower = select i1 %asymmetric, i64 1, i64 2
  call void @num_small(ptr %rem, i64 %quad)
  call void @num_small(ptr %low, i64 %lower)
  call void @num_small(ptr %high, i64 2)
  %odd = trunc i64 %m to i1
  %even = xor i1 %odd, true
  br label %normalize
normalize:
  %power = phi i32 [ 0, %init ], [ %down_power, %scale ]
  %has_one = call i1 @num_ge(ptr %rem, ptr %den)
  br i1 %has_one, label %next, label %scale
scale:
  call void @num_mul_add(ptr %rem, i32 10, i32 0)
  call void @num_mul_add(ptr %low, i32 10, i32 0)
  call void @num_mul_add(ptr %high, i32 10, i32 0)
  %down_power = sub i32 %power, 1
  br label %normalize
next:
  %pos = phi i32 [ 0, %normalize ], [ %count, %extend ]
  br label %quotient
quotient:
  %digit = phi i8 [ 48, %next ], [ %inc, %subtract ]
  %again = call i1 @num_ge(ptr %rem, ptr %den)
  br i1 %again, label %subtract, label %boundaries
subtract:
  call void @num_subtract(ptr %rem, ptr %den)
  %inc = add i8 %digit, 1
  br label %quotient
boundaries:
  %dst = getelementptr i8, ptr %digits, i32 %pos
  store i8 %digit, ptr %dst, align 1
  %count = add i32 %pos, 1
  call void @llvm.memcpy.p0.p0.i64(ptr %rest, ptr %den, i64 144, i1 false)
  call void @num_subtract(ptr %rest, ptr %rem)
  %down = call i1 @num_within(ptr %rem, ptr %low, i1 %even)
  %up = call i1 @num_within(ptr %rest, ptr %high, i1 %even)
  %finished = or i1 %down, %up
  br i1 %finished, label %round, label %extend
extend:
  call void @num_mul_add(ptr %rem, i32 10, i32 0)
  call void @num_mul_add(ptr %low, i32 10, i32 0)
  call void @num_mul_add(ptr %high, i32 10, i32 0)
  br label %next
round:
  %digit_odd = trunc i8 %digit to i1
  %near_up = call i1 @num_within(ptr %rest, ptr %rem, i1 %digit_odd)
  %must_up = xor i1 %down, true
  %prefer_up = or i1 %near_up, %must_up
  %increment = and i1 %up, %prefer_up
  br i1 %increment, label %carry, label %emit
carry:
  %cursor = phi i32 [ %count, %round ], [ %prev, %nine ]
  %prev = sub i32 %cursor, 1
  %ptr = getelementptr i8, ptr %digits, i32 %prev
  %ch = load i8, ptr %ptr, align 1
  %is_nine = icmp eq i8 %ch, 57
  br i1 %is_nine, label %nine, label %increment_last
nine:
  %all_nines = icmp eq i32 %prev, 0
  br i1 %all_nines, label %increase_power, label %carry
increase_power:
  store i8 49, ptr %digits, align 1
  %power1 = add i32 %power, 1
  br label %emit
increment_last:
  %ch1 = add i8 %ch, 1
  store i8 %ch1, ptr %ptr, align 1
  br label %emit
emit:
  %n = phi i32 [ %count, %round ], [ 1, %increase_power ], [ %cursor, %increment_last ]
  %p = phi i32 [ %power, %round ], [ %power1, %increase_power ], [ %power, %increment_last ]
  %written = call i32 @num_emit_digits(ptr %out, ptr %digits, i32 %n, i32 %p)
  ret i32 %written
}
