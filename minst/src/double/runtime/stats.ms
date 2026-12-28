use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

pub fn stat_reset() {
    mem.atomic_store_i32(data.stat_count(), 0)
    var i: i64 = 0
    loop {
        let sp: usize = data.stat_slots() + i as usize * layout.PBRT_STAT_SLOT_SIZE
        mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_NAME, 0 as i64)
        mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_VALUE, 0)
        mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_DENOMINATOR, 0)
        let i1: i64 = i + 1
        if !(i1 as u64 < 128 as u64) {
            break
        }
        i = i1
    }
}

pub fn stat_register(name: usize, kind: i32) -> i32 {
    if name == 0 {
        return -1
    }
    var cur: i32 = 0
    var exit_cas_loop: i32 = 0
    loop {
        cur = mem.atomic_load_i32(data.stat_count())
        if cur as u32 >= 128 as u32 {
            exit_cas_loop = 0
            break
        }
        let res: rec.I32FlagResult = vec.exchange_i32(data.stat_count(), cur, cur + 1)
        if !res.flag {
            continue
        }
        exit_cas_loop = 1
        break
    }
    if exit_cas_loop == 0 {
        return -1
    }
    let sp: usize = data.stat_slots() + cur as u32 as i64 as usize * layout.PBRT_STAT_SLOT_SIZE
    mem.store_i32(sp + layout.PBRT_STAT_SLOT_KIND, kind)
    mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_VALUE, 0)
    mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_DENOMINATOR, 0)
    mem.atomic_store_i64(sp + layout.PBRT_STAT_SLOT_NAME, name as i64)
    return cur
}

pub fn stat_add(slot_id: i32, delta: i64) {
    let ok1: bool = slot_id >= 0
    if !(ok1 && (slot_id < 128)) {
        return
    }
    let vp: usize = data.stat_slots() + slot_id as u32 as i64 as usize * layout.PBRT_STAT_SLOT_SIZE + layout.PBRT_STAT_SLOT_VALUE
    mem.atomic_fetch_add_i64(vp, delta)
}

fn stat_add_ratio(slot_id: i32, num: i64, den: i64) {
    let ok1: bool = slot_id >= 0
    if !(ok1 && (slot_id < 128)) {
        return
    }
    let i64_value: i64 = slot_id as u32 as i64
    let vp: usize = data.stat_slots() + i64_value as usize * layout.PBRT_STAT_SLOT_SIZE + layout.PBRT_STAT_SLOT_VALUE
    let dp: usize = data.stat_slots() + i64_value as usize * layout.PBRT_STAT_SLOT_SIZE + layout.PBRT_STAT_SLOT_DENOMINATOR
    mem.atomic_fetch_add_i64(vp, num)
    mem.atomic_fetch_add_i64(dp, den)
}

pub fn stat_get(slot_id: i32) -> i64 {
    let ok1: bool = slot_id >= 0
    if !(ok1 && (slot_id < 128)) {
        return 0
    }
    let vp: usize = data.stat_slots() + slot_id as u32 as i64 as usize * layout.PBRT_STAT_SLOT_SIZE + layout.PBRT_STAT_SLOT_VALUE
    let v: i64 = mem.atomic_load_i64(vp)
    return v
}

pub fn stat_print() {
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let cnt0: i32 = mem.atomic_load_i32(data.stat_count())
    let cnt: i32 = if cnt0 > 128 { 128 } else { cnt0 }
    if !(cnt > 0) {
        return
    }
    ffi.lml_buf_init(buf)
    ffi.lml_buf_push_cstr(buf, mem.literal("Statistics:\n"))
    var i: i32 = 0
    loop {
        let sp: usize = data.stat_slots() + i as u32 as i64 as usize * layout.PBRT_STAT_SLOT_SIZE
        let kp: usize = sp + layout.PBRT_STAT_SLOT_KIND
        let vp: usize = sp + layout.PBRT_STAT_SLOT_VALUE
        let dp: usize = sp + layout.PBRT_STAT_SLOT_DENOMINATOR
        let nm: usize = mem.atomic_load_i64(sp + layout.PBRT_STAT_SLOT_NAME) as usize
        if nm != 0 {
            let kd: i32 = mem.load_i32(kp)
            let vv: i64 = mem.atomic_load_i64(vp)
            let dv: i64 = mem.atomic_load_i64(dp)
            ffi.lml_buf_push_cstr(buf, mem.literal("    "))
            ffi.lml_buf_push_cstr(buf, nm)
            ffi.lml_buf_push_cstr(buf, mem.literal(": "))
            ffi.lml_fmt_i64(buf, vv)
            if kd == 1 {
                ffi.lml_buf_push_cstr(buf, mem.literal(" / "))
                ffi.lml_fmt_i64(buf, dv)
            }
            ffi.lml_buf_push_cstr(buf, mem.literal("\n"))
        }
        let i1: i32 = i + 1
        if !(i1 < cnt) {
            break
        }
        i = i1
    }
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len_value: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    let ok_w0: bool = data_value != 0
    if ok_w0 && (len_value > 0) {
        ffi.lml_stdout_write(data_value, len_value)
    }
    ffi.lml_buf_free(buf)
}
