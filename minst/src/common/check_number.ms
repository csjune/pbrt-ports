// SPDX-License-Identifier: Apache-2.0
// The long decimal literals are exact expansions of 2^-149 and 2^-1074.
use abi.calls as ffi
use common.number
use std.native as mem

fn check(single: bool, cli: bool, s: usize, expected: u64) -> bool {
    return number.number_bits(s, ffi.lml_str_len(s) as usize, single, cli) == expected
}

fn check32() -> bool {
    var good = true
    good = check(true, false, mem.literal("0.5000000298023223876953125"), 0x3f000000) && good
    good = check(true, false, mem.literal("0.50000002980232238770"), 0x3f000001) && good
    good = check(true, false, mem.literal("50000002980232238770e-20"), 0x3f000001) && good
    good = check(true, true, mem.literal("0.5000000298023223876953125"), 0x3f000000) && good
    good = check(true, true, mem.literal("0.50000002980232238770"), 0x3f000001) && good
    good = check(true, true, mem.literal("50000002980232238770e-20"), 0x3f000001) && good
    good = check(true, true, mem.literal("0x1p-2"), 0x3e800000) && good
    good = check(true, true, mem.literal("0X1.8P-1"), 0x3f400000) && good
    good = check(true, true, mem.literal(" \t+0X.8P+1"), 0x3f800000) && good
    good = check(true, true, mem.literal("-0x0p99999999999999999999"), 0x80000000) && good
    good = check(true, true, mem.literal("0x1.000001p0"), 0x3f800000) && good
    good = check(true, true, mem.literal("0x1.00000100000000000001p0"), 0x3f800001) && good
    good = check(true, true, mem.literal("0x1p-149"), 0x00000001) && good
    good = check(true, true, mem.literal("140129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-149"), 0x00000001) && good
    good = check(true, true, mem.literal("1.17549435e-38"), 0x00800000) && good
    good = check(true, true, mem.literal("0x1.ffffffp-127"), 0x00800000) && good
    good = check(true, true, mem.literal("0x1.fffffep-127"), number.INVALID) && good
    good = check(true, true, mem.literal("0x1.000001p-127"), number.INVALID) && good
    good = check(true, true, mem.literal("0x1.1p-149"), number.INVALID) && good
    good = check(true, true, mem.literal("1e-40"), number.INVALID) && good
    good = check(true, true, mem.literal("0x1p128"), number.INVALID) && good
    good = check(true, true, mem.literal("1e99999999999999999999999"), number.INVALID) && good
    good = check(true, false, mem.literal("0x1.8p-1"), number.INVALID) && good
    good = check(true, false, mem.literal("-1e-99999999999999999999"), 0x80000000) && good
    good = check(true, false, mem.literal("1e+"), number.INVALID) && good
    return good && long_exponent(true, 0x3f000000)
}

fn check64() -> bool {
    var good = true
    good = check(false, false, mem.literal("0.500000000000000055511151231257827021181583404541015625"), 0x3fe0000000000000) && good
    good = check(false, false, mem.literal("0.50000000000000005552"), 0x3fe0000000000001) && good
    good = check(false, false, mem.literal("50000000000000005552e-20"), 0x3fe0000000000001) && good
    good = check(false, true, mem.literal("0.500000000000000055511151231257827021181583404541015625"), 0x3fe0000000000000) && good
    good = check(false, true, mem.literal("0.50000000000000005552"), 0x3fe0000000000001) && good
    good = check(false, true, mem.literal("50000000000000005552e-20"), 0x3fe0000000000001) && good
    good = check(false, true, mem.literal("0x1p-2"), 0x3fd0000000000000) && good
    good = check(false, true, mem.literal("0X1.8P-1"), 0x3fe8000000000000) && good
    good = check(false, true, mem.literal(" \t+0X.8P+1"), 0x3ff0000000000000) && good
    good = check(false, true, mem.literal("-0x0p99999999999999999999"), 0x8000000000000000) && good
    good = check(false, true, mem.literal("0x1.00000000000008p0"), 0x3ff0000000000000) && good
    good = check(false, true, mem.literal("0x1.00000000000008000001p0"), 0x3ff0000000000001) && good
    good = check(false, true, mem.literal("0x1p-1074"), 0x0000000000000001) && good
    good = check(false, true, mem.literal("4940656458412465441765687928682213723650598026143247644255856825006755072702087518652998363616359923797965646954457177309266567103559397963987747960107818781263007131903114045278458171678489821036887186360569987307230500063874091535649843873124733972731696151400317153853980741262385655911710266585566867681870395603106249319452715914924553293054565444011274801297099995419319894090804165633245247571478690147267801593552386115501348035264934720193790268107107491703332226844753335720832431936092382893458368060106011506169809753078342277318329247904982524730776375927247874656084778203734469699533647017972677717585125660551199131504891101451037862738167250955837389733598993664809941164205702637090279242767544565229087538682506419718265533447265625e-1074"), 0x0000000000000001) && good
    good = check(false, true, mem.literal("2.2250738585072014e-308"), 0x0010000000000000) && good
    good = check(false, true, mem.literal("0x1.fffffffffffff8p-1023"), 0x0010000000000000) && good
    good = check(false, true, mem.literal("0x1.fffffffffffffp-1023"), number.INVALID) && good
    good = check(false, true, mem.literal("0x1.00000000000008p-1023"), number.INVALID) && good
    good = check(false, true, mem.literal("0x1.1p-1074"), number.INVALID) && good
    good = check(false, true, mem.literal("1e-310"), number.INVALID) && good
    good = check(false, true, mem.literal("0x1p1024"), number.INVALID) && good
    good = check(false, true, mem.literal("1e99999999999999999999999"), number.INVALID) && good
    good = check(false, false, mem.literal("0x1.8p-1"), number.INVALID) && good
    good = check(false, false, mem.literal("-1e-99999999999999999999"), 0x8000000000000000) && good
    good = check(false, false, mem.literal("1e+"), number.INVALID) && good
    return good && long_exponent(false, 0x3fe0000000000000)
}

fn long_exponent(single: bool, half: u64) -> bool {
    let text = mem.stack(10008, 1)
    mem.store_u8(text, 53)
    mem.fill(text + 1, 48, 9999)
    mem.copy(text + 10000, mem.literal("e-100000"), 8)
    let short_exp = number.number_bits(text, 10007, single, true)
    let scene = number.number_bits(text, 10008, single, false)
    let cli = number.number_bits(text, 10008, single, true)
    return short_exp == half && scene == 0 && cli == number.INVALID
}

pub fn run() {
    ffi.lml_test_record(mem.literal("number/binary32_rounding"), check32() as i32)
    ffi.lml_test_record(mem.literal("number/binary64_rounding"), check64() as i32)
}
