// zig/src/codec/deflate.zig — Zero-CRT RFC 1951/1950/1952 DEFLATE, zlib, gzip, CRC32, Adler32.
// Ported faithfully from c/src/codec/deflate.c.
const std = @import("std");

pub const Error = error{
    InvalidData,
    OutputTooLarge,
    InvalidHeader,
    ChecksumMismatch,
};

// ============================================================================
// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320, comptime Slicing-by-8)
// ============================================================================

const crc32_s8: [8][256]u32 = blk: {
    @setEvalBranchQuota(100_000);
    var tbl: [8][256]u32 = undefined;
    for (0..256) |idx| {
        var c: u32 = @intCast(idx);
        for (0..8) |_| {
            c = if ((c & 1) != 0) (c >> 1) ^ 0xEDB8_8320 else (c >> 1);
        }
        tbl[0][idx] = c;
    }
    for (0..256) |idx| {
        var c = tbl[0][idx];
        for (1..8) |k| {
            c = tbl[0][c & 0xFF] ^ (c >> 8);
            tbl[k][idx] = c;
        }
    }
    break :blk tbl;
};

pub fn crc32(crc: u32, data: []const u8) u32 {
    if (data.len == 0) return crc;
    var c: u32 = crc ^ 0xFFFF_FFFF;
    var idx: usize = 0;
    while (idx + 8 <= data.len) : (idx += 8) {
        const lo = std.mem.readInt(u32, data[idx..][0..4], .little);
        const hi = std.mem.readInt(u32, data[idx + 4 ..][0..4], .little);
        c ^= lo;
        c = crc32_s8[7][c & 0xFF] ^
            crc32_s8[6][(c >> 8) & 0xFF] ^
            crc32_s8[5][(c >> 16) & 0xFF] ^
            crc32_s8[4][(c >> 24) & 0xFF] ^
            crc32_s8[3][hi & 0xFF] ^
            crc32_s8[2][(hi >> 8) & 0xFF] ^
            crc32_s8[1][(hi >> 16) & 0xFF] ^
            crc32_s8[0][(hi >> 24) & 0xFF];
    }
    while (idx < data.len) : (idx += 1) {
        c = crc32_s8[0][(c ^ data[idx]) & 0xFF] ^ (c >> 8);
    }
    return c ^ 0xFFFF_FFFF;
}

// ============================================================================
// Adler-32 (RFC 1950)
// ============================================================================

pub fn adler32(adler: u32, data: []const u8) u32 {
    const mod_adler: u32 = 65521;
    const nmax: usize = 5552;
    var s1: u32 = adler & 0xFFFF;
    var s2: u32 = (adler >> 16) & 0xFFFF;
    if (data.len == 0) return (s2 << 16) | s1;

    const weights: @Vector(16, u32) = .{ 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };
    var pos: usize = 0;
    while (pos < data.len) {
        const chunk = @min(data.len - pos, nmax);
        const end = pos + chunk;
        while (pos + 16 <= end) : (pos += 16) {
            const bytes: @Vector(16, u8) = data[pos..][0..16].*;
            const v: @Vector(16, u32) = bytes;
            const sum_b: u32 = @reduce(.Add, v);
            const sum_w: u32 = @reduce(.Add, v * weights);
            s2 += s1 * 16 + sum_w;
            s1 += sum_b;
        }
        while (pos < end) : (pos += 1) {
            s1 += data[pos];
            s2 += s1;
        }
        s1 %= mod_adler;
        s2 %= mod_adler;
    }
    return (s2 << 16) | s1;
}

// ============================================================================
// RFC 1951 Tables & Bit Helpers
// ============================================================================

const len_base = [29]u16{
    3,  4,  5,  6,   7,   8,   9,   10,  11,  13,  15,  17,  19,  23, 27, 31,
    35, 43, 51, 59,  67,  83,  99,  115, 131, 163, 195, 227, 258,
};
const len_extra = [29]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};
const dist_base = [30]u16{
    1,    2,    3,    4,    5,    7,    9,    13,    17,    25,
    33,   49,   65,   97,   129,  193,  257,  385,   513,   769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
};
const dist_extra = [30]u8{
    0, 0, 0,  0,  1,  1,  2,  2,  3,  3,
    4, 4, 5,  5,  6,  6,  7,  7,  8,  8,
    9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};
const cl_order = [19]u8{
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
};

inline fn bitrevN(v: u16, n: u5) u16 {
    return @bitReverse(v) >> @as(u4, @intCast(16 - n));
}

fn shrinkOwned(allocator: std.mem.Allocator, buf: []u8, len: usize) ![]u8 {
    if (len == 0) {
        allocator.free(buf);
        return &.{};
    }
    if (len == buf.len) return buf;
    if (allocator.resize(buf, len)) return buf[0..len];
    const exact = try allocator.alloc(u8, len);
    @memcpy(exact, buf[0..len]);
    allocator.free(buf);
    return exact;
}

// ============================================================================
// Inflate BitReader & 2-Level Canonical Huffman Table
// ============================================================================

const InfBitReader = struct {
    src: []const u8,
    pos: usize = 0,
    bitbuf: u64 = 0,
    bits: u32 = 0,

    // Maintain invariant: bits <= 63, and all bits >= bits in bitbuf are 0.
    inline fn refill(self: *InfBitReader) void {
        if (self.src.len - self.pos >= 8) {
            if (self.bits <= 55) {
                const w = std.mem.readInt(u64, self.src[self.pos..][0..8], .little);
                self.bitbuf |= w << @as(u6, @intCast(self.bits));
                const consume = (63 - self.bits) >> 3;
                self.pos += consume;
                self.bits += consume << 3;
                self.bitbuf &= (@as(u64, 1) << @as(u6, @intCast(self.bits))) - 1;
            }
        } else {
            while (self.bits <= 55 and self.pos < self.src.len) {
                self.bitbuf |= @as(u64, self.src[self.pos]) << @as(u6, @intCast(self.bits));
                self.pos += 1;
                self.bits += 8;
            }
        }
    }

    inline fn ensure(self: *InfBitReader, n: u32) bool {
        if (self.bits < n) {
            self.refill();
            if (self.bits < n) return false;
        }
        return true;
    }

    inline fn readBits(self: *InfBitReader, n: u5) ?u32 {
        if (n == 0) return 0;
        if (!self.ensure(n)) return null;
        const mask = (@as(u64, 1) << @as(u6, @intCast(n))) - 1;
        const val: u32 = @intCast(self.bitbuf & mask);
        self.bitbuf >>= @as(u6, @intCast(n));
        self.bits -= n;
        return val;
    }

    inline fn alignByte(self: *InfBitReader) void {
        const drop: u32 = self.bits & 7;
        self.bitbuf >>= @as(u6, @intCast(drop));
        self.bits -= drop;
        const whole: usize = self.bits >> 3;
        self.pos -= whole;
        self.bitbuf = 0;
        self.bits = 0;
    }
};

// Entry encoding:
//   Direct:   bit31 = 0, bits 16..30 = symbol, bits 0..7 = bit_len (1..15)
//   Subtable: bit31 = 1, bits 16..30 = sub_offset, bits 0..7 = sub_bits (1..8)
//   Invalid:  0
const HUFF_LIT_ROOT_BITS: u5 = 10;
const HUFF_DIST_ROOT_BITS: u5 = 8;
const HUFF_CL_ROOT_BITS: u5 = 7;

const HuffTable = struct {
    entries: [2048]u32 = @splat(0),
    root_bits: u5 = 0,
    root_mask: u32 = 0,

    fn build(
        self: *HuffTable,
        lengths: []const u8,
        root_bits: u5,
        allow_empty: bool,
        allow_single: bool,
    ) bool {
        var count: [16]u32 = @splat(0);
        var max_len: u32 = 0;
        var num_used: u32 = 0;
        for (lengths) |l_byte| {
            const l: u32 = l_byte;
            if (l > 15) return false;
            if (l > 0) {
                count[l] += 1;
                num_used += 1;
                if (l > max_len) max_len = l;
            }
        }

        self.root_bits = root_bits;
        const root_size: u32 = @as(u32, 1) << root_bits;
        self.root_mask = root_size - 1;

        if (num_used == 0) {
            if (!allow_empty) return false;
            @memset(self.entries[0..root_size], 0);
            return true;
        }

        // Check Kraft's inequality (over-subscribed / incomplete).
        var left: i32 = 1;
        for (1..16) |l| {
            left <<= 1;
            left -= @intCast(count[l]);
            if (left < 0) return false;
        }
        if (left > 0 and !(allow_single and num_used == 1 and max_len == 1))
            return false;

        var next_code: [16]u32 = @splat(0);
        var code: u32 = 0;
        for (1..16) |l| {
            code = (code + count[l - 1]) << 1;
            next_code[l] = code;
        }

        var sym_rev: [320]u16 = undefined;
        var prefix_max: [1024]u8 = undefined;
        @memset(prefix_max[0..root_size], 0);
        @memset(self.entries[0..root_size], 0);

        for (lengths, 0..) |l_byte, sym| {
            const l: u32 = l_byte;
            if (l == 0) continue;
            const c: u16 = @intCast(next_code[l]);
            next_code[l] += 1;
            const r = bitrevN(c, @intCast(l));
            sym_rev[sym] = r;
            if (l > root_bits) {
                const pref: usize = r & self.root_mask;
                if (l > prefix_max[pref]) prefix_max[pref] = @intCast(l);
            }
        }

        // Allocate subtables.
        var sub_pos: u32 = root_size;
        const total_cap: u32 = self.entries.len;
        for (0..root_size) |p| {
            if (prefix_max[p] > root_bits) {
                const sb: u5 = @intCast(prefix_max[p] - root_bits);
                const sz: u32 = @as(u32, 1) << sb;
                if (sub_pos + sz > total_cap) return false;
                self.entries[p] = 0x8000_0000 | (sub_pos << 16) | @as(u32, sb);
                @memset(self.entries[sub_pos .. sub_pos + sz], 0);
                sub_pos += sz;
            }
        }

        // Fill root & subtable entries.
        for (lengths, 0..) |l_byte, sym| {
            const l: u32 = l_byte;
            if (l == 0) continue;
            const r: u32 = sym_rev[sym];
            const sym32: u32 = @intCast(sym);
            if (l <= root_bits) {
                const entry = (sym32 << 16) | l;
                const step: u32 = @as(u32, 1) << @as(u5, @intCast(l));
                var idx = r;
                while (idx < root_size) : (idx += step) {
                    self.entries[idx] = entry;
                }
            } else {
                const pref: usize = r & self.root_mask;
                const pe = self.entries[pref];
                const sub_off = (pe >> 16) & 0x7FFF;
                const sb: u5 = @intCast(pe & 0xFF);
                const sl: u5 = @intCast(l - root_bits);
                const entry = (sym32 << 16) | @as(u32, sl);
                const step: u32 = @as(u32, 1) << sl;
                const sub_sz: u32 = @as(u32, 1) << sb;
                var idx = r >> root_bits;
                while (idx < sub_sz) : (idx += step) {
                    self.entries[sub_off + idx] = entry;
                }
            }
        }
        return true;
    }

    inline fn decode(self: *const HuffTable, br: *InfBitReader) ?u32 {
        if (br.bits < 15) br.refill();
        const e = self.entries[@intCast(br.bitbuf & self.root_mask)];
        if ((e & 0x8000_0000) == 0) {
            const bit_len = e & 0xFF;
            if (bit_len == 0 or br.bits < bit_len) return null;
            br.bitbuf >>= @as(u6, @intCast(bit_len));
            br.bits -= bit_len;
            return e >> 16;
        }
        // 2-level subtable lookup
        if (br.bits < self.root_bits) return null;
        const sub_off = (e >> 16) & 0x7FFF;
        const sb: u5 = @intCast(e & 0xFF);
        const sub_idx: u32 = @intCast((br.bitbuf >> @as(u6, self.root_bits)) & ((@as(u32, 1) << sb) - 1));
        const se = self.entries[sub_off + sub_idx];
        const slen = se & 0xFF;
        const total = @as(u32, self.root_bits) + slen;
        if (slen == 0 or br.bits < total) return null;
        br.bitbuf >>= @as(u6, @intCast(total));
        br.bits -= total;
        return se >> 16;
    }
};

// ============================================================================
// Unified Inflate Core (fixed-cap or growable output)
// ============================================================================

const InfOutBuf = struct {
    allocator: ?std.mem.Allocator = null,
    buf: []u8,
    len: usize = 0,
    max_out: usize = 0,
    growable: bool = false,

    fn ensure(self: *InfOutBuf, extra: usize) !void {
        if (extra <= self.buf.len - self.len) return;
        if (!self.growable) return error.OutputTooLarge;
        const need = std.math.add(usize, self.len, extra) catch return error.OutputTooLarge;
        const limit: usize = if (self.max_out != 0) self.max_out else (1024 * 1024 * 1024);
        if (need > limit) return error.OutputTooLarge;
        var ncap: usize = if (self.buf.len != 0) self.buf.len else 4096;
        while (ncap < need) {
            if (ncap >= limit / 2) {
                ncap = limit;
                break;
            }
            ncap *= 2;
        }
        if (ncap < need) ncap = need;
        self.buf = try self.allocator.?.realloc(self.buf, ncap);
    }
};

fn inflateCore(src: []const u8, ob: *InfOutBuf, out_consumed: ?*usize) !void {
    // Concatenated gzip members share output storage, never a DEFLATE dictionary.
    const history_start = ob.len;
    var br = InfBitReader{ .src = src };
    var lit_tbl = HuffTable{};
    var dist_tbl = HuffTable{};

    while (true) {
        const bfinal = br.readBits(1) orelse return error.InvalidData;
        const btype = br.readBits(2) orelse return error.InvalidData;

        if (btype == 0) {
            // Stored (uncompressed) block
            br.alignByte();
            if (br.src.len - br.pos < 4) return error.InvalidData;
            const blen = std.mem.readInt(u16, br.src[br.pos..][0..2], .little);
            const nlen = std.mem.readInt(u16, br.src[br.pos + 2 ..][0..2], .little);
            br.pos += 4;
            if ((blen ^ 0xFFFF) != nlen) return error.InvalidData;
            if (br.src.len - br.pos < blen) return error.InvalidData;
            try ob.ensure(blen);
            if (blen > 0) {
                @memcpy(ob.buf[ob.len .. ob.len + blen], br.src[br.pos .. br.pos + blen]);
                br.pos += blen;
                ob.len += blen;
            }
        } else if (btype == 1 or btype == 2) {
            if (btype == 1) {
                var ll: [288]u8 = undefined;
                var dl: [32]u8 = undefined;
                for (0..144) |idx| ll[idx] = 8;
                for (144..256) |idx| ll[idx] = 9;
                for (256..280) |idx| ll[idx] = 7;
                for (280..288) |idx| ll[idx] = 8;
                @memset(&dl, 5);
                if (!lit_tbl.build(&ll, HUFF_LIT_ROOT_BITS, false, false)) return error.InvalidData;
                if (!dist_tbl.build(&dl, HUFF_DIST_ROOT_BITS, true, true)) return error.InvalidData;
            } else {
                const hlit = (br.readBits(5) orelse return error.InvalidData) + 257;
                const hdist = (br.readBits(5) orelse return error.InvalidData) + 1;
                const hclen = (br.readBits(4) orelse return error.InvalidData) + 4;
                if (hlit > 286 or hdist > 30 or hclen > 19) return error.InvalidData;

                var cl_lens: [19]u8 = @splat(0);
                for (0..hclen) |idx| {
                    cl_lens[cl_order[idx]] = @intCast(br.readBits(3) orelse return error.InvalidData);
                }
                var cl_tbl = HuffTable{};
                if (!cl_tbl.build(&cl_lens, HUFF_CL_ROOT_BITS, false, true)) return error.InvalidData;

                var lens: [286 + 32]u8 = undefined;
                const total = hlit + hdist;
                var idx: u32 = 0;
                while (idx < total) {
                    const sym = cl_tbl.decode(&br) orelse return error.InvalidData;
                    if (sym < 16) {
                        lens[idx] = @intCast(sym);
                        idx += 1;
                    } else if (sym == 16) {
                        if (idx == 0) return error.InvalidData;
                        const rep = (br.readBits(2) orelse return error.InvalidData) + 3;
                        if (idx + rep > total) return error.InvalidData;
                        const prev_val = lens[idx - 1];
                        @memset(lens[idx .. idx + rep], prev_val);
                        idx += rep;
                    } else if (sym == 17) {
                        const rep = (br.readBits(3) orelse return error.InvalidData) + 3;
                        if (idx + rep > total) return error.InvalidData;
                        @memset(lens[idx .. idx + rep], 0);
                        idx += rep;
                    } else if (sym == 18) {
                        const rep = (br.readBits(7) orelse return error.InvalidData) + 11;
                        if (idx + rep > total) return error.InvalidData;
                        @memset(lens[idx .. idx + rep], 0);
                        idx += rep;
                    } else {
                        return error.InvalidData;
                    }
                }
                if (lens[256] == 0) return error.InvalidData; // EOB must have a code
                if (!lit_tbl.build(lens[0..hlit], HUFF_LIT_ROOT_BITS, false, true)) return error.InvalidData;
                if (!dist_tbl.build(lens[hlit .. hlit + hdist], HUFF_DIST_ROOT_BITS, true, true)) return error.InvalidData;
            }

            // Decode Huffman block — fast register-cached inner loop when safe slack remains
            var block_done = false;
            {
                var pos = br.pos;
                const in_fast: usize = if (src.len >= 16) src.len - 16 else 0;
                var bitbuf = br.bitbuf;
                var bits = br.bits;
                const out_buf = ob.buf;
                var out_len = ob.len;
                const out_cap = out_buf.len;
                const lit_ent = &lit_tbl.entries;
                const dist_ent = &dist_tbl.entries;
                const lit_mask = lit_tbl.root_mask;
                const dist_mask = dist_tbl.root_mask;

                // Fast loop: >= 16 input bytes & >= 266 output bytes slack -> zero bounds checks
                while (pos < in_fast and out_len + 266 <= out_cap) {
                    if (bits < 48) {
                        const w = std.mem.readInt(u64, src[pos..][0..8], .little);
                        bitbuf |= w << @as(u6, @intCast(bits));
                        const consume = (63 - bits) >> 3;
                        pos += consume;
                        bits += consume << 3;
                        bitbuf &= (@as(u64, 1) << @as(u6, @intCast(bits))) - 1;
                    }
                    const e = lit_ent[@intCast(bitbuf & lit_mask)];
                    var sym: u32 = undefined;
                    if ((e & 0x8000_0000) == 0) {
                        const blen = e & 0xFF;
                        if (blen == 0) return error.InvalidData;
                        bitbuf >>= @as(u6, @intCast(blen));
                        bits -= blen;
                        sym = e >> 16;
                    } else {
                        const sub_off = (e >> 16) & 0x7FFF;
                        const sb: u5 = @intCast(e & 0xFF);
                        const sub_idx: u32 = @intCast((bitbuf >> HUFF_LIT_ROOT_BITS) & ((@as(u32, 1) << sb) - 1));
                        const se = lit_ent[sub_off + sub_idx];
                        const slen = se & 0xFF;
                        if (slen == 0) return error.InvalidData;
                        const total = @as(u32, HUFF_LIT_ROOT_BITS) + slen;
                        bitbuf >>= @as(u6, @intCast(total));
                        bits -= total;
                        sym = se >> 16;
                    }

                    if (sym < 256) {
                        out_buf[out_len] = @intCast(sym);
                        out_len += 1;
                        // Try decoding a second back-to-back literal before refilling (common in PNGs)
                        const e2 = lit_ent[@intCast(bitbuf & lit_mask)];
                        if ((e2 & 0x8000_0000) == 0) {
                            const len2 = e2 & 0xFF;
                            const sym2 = e2 >> 16;
                            if (sym2 < 256 and len2 > 0 and bits >= len2) {
                                bitbuf >>= @as(u6, @intCast(len2));
                                bits -= len2;
                                out_buf[out_len] = @intCast(sym2);
                                out_len += 1;
                            }
                        }
                        continue;
                    }
                    if (sym == 256) {
                        block_done = true;
                        break;
                    }

                    const li = sym - 257;
                    if (li >= 29) return error.InvalidData;
                    var length: u32 = len_base[li];
                    const lextra: u32 = len_extra[li];
                    if (lextra > 0) {
                        length += @intCast(bitbuf & ((@as(u64, 1) << @as(u6, @intCast(lextra))) - 1));
                        bitbuf >>= @as(u6, @intCast(lextra));
                        bits -= lextra;
                    }

                    // Ensure >= 28 bits for dist huff (max 15) + dist extra (max 13)
                    if (bits < 28) {
                        const w = std.mem.readInt(u64, src[pos..][0..8], .little);
                        bitbuf |= w << @as(u6, @intCast(bits));
                        const consume = (63 - bits) >> 3;
                        pos += consume;
                        bits += consume << 3;
                        bitbuf &= (@as(u64, 1) << @as(u6, @intCast(bits))) - 1;
                    }
                    const de = dist_ent[@intCast(bitbuf & dist_mask)];
                    var dsym: u32 = undefined;
                    if ((de & 0x8000_0000) == 0) {
                        const dlen = de & 0xFF;
                        if (dlen == 0) return error.InvalidData;
                        bitbuf >>= @as(u6, @intCast(dlen));
                        bits -= dlen;
                        dsym = de >> 16;
                    } else {
                        const sub_off = (de >> 16) & 0x7FFF;
                        const sb: u5 = @intCast(de & 0xFF);
                        const sub_idx: u32 = @intCast((bitbuf >> HUFF_DIST_ROOT_BITS) & ((@as(u32, 1) << sb) - 1));
                        const se = dist_ent[sub_off + sub_idx];
                        const slen = se & 0xFF;
                        if (slen == 0) return error.InvalidData;
                        const total = @as(u32, HUFF_DIST_ROOT_BITS) + slen;
                        bitbuf >>= @as(u6, @intCast(total));
                        bits -= total;
                        dsym = se >> 16;
                    }
                    if (dsym >= 30) return error.InvalidData;
                    var dist: u32 = dist_base[dsym];
                    const dextra: u32 = dist_extra[dsym];
                    if (dextra > 0) {
                        dist += @intCast(bitbuf & ((@as(u64, 1) << @as(u6, @intCast(dextra))) - 1));
                        bitbuf >>= @as(u6, @intCast(dextra));
                        bits -= dextra;
                    }
                    if (dist == 0 or dist > out_len - history_start) return error.InvalidData;

                    const dst = out_buf[out_len..];
                    const msrc_off = out_len - dist;
                    if (dist >= 8) {
                        var copied: usize = 0;
                        while (copied < length) : (copied += 8) {
                            const chunk: [8]u8 = out_buf[msrc_off + copied ..][0..8].*;
                            dst[copied..][0..8].* = chunk;
                        }
                    } else if (dist == 1) {
                        const fill_bytes: [8]u8 = @splat(out_buf[msrc_off]);
                        var copied: usize = 0;
                        while (copied < length) : (copied += 8) {
                            dst[copied..][0..8].* = fill_bytes;
                        }
                    } else {
                        for (0..length) |k| {
                            out_buf[out_len + k] = out_buf[msrc_off + k];
                        }
                    }
                    out_len += length;
                }

                // Sync back (re-mask upper bits invariant before tail loop)
                br.pos = pos;
                br.bits = bits;
                br.bitbuf = if (bits < 64) (bitbuf & ((@as(u64, 1) << @as(u6, @intCast(bits))) - 1)) else bitbuf;
                ob.len = out_len;
            }

            // Safe tail loop (near end of input or growable output buffer)
            if (!block_done) {
                while (true) {
                    const sym = lit_tbl.decode(&br) orelse return error.InvalidData;
                    if (sym < 256) {
                        if (ob.len >= ob.buf.len) try ob.ensure(1);
                        ob.buf[ob.len] = @intCast(sym);
                        ob.len += 1;
                    } else if (sym == 256) {
                        break;
                    } else {
                        const li = sym - 257;
                        if (li >= 29) return error.InvalidData;
                        var length: u32 = len_base[li];
                        const lextra: u32 = len_extra[li];
                        if (lextra > 0) {
                            if (br.bits < lextra) {
                                br.refill();
                                if (br.bits < lextra) return error.InvalidData;
                            }
                            length += @intCast(br.bitbuf & ((@as(u64, 1) << @as(u6, @intCast(lextra))) - 1));
                            br.bitbuf >>= @as(u6, @intCast(lextra));
                            br.bits -= lextra;
                        }

                        const dsym = dist_tbl.decode(&br) orelse return error.InvalidData;
                        if (dsym >= 30) return error.InvalidData;
                        var dist: u32 = dist_base[dsym];
                        const dextra: u32 = dist_extra[dsym];
                        if (dextra > 0) {
                            if (br.bits < dextra) {
                                br.refill();
                                if (br.bits < dextra) return error.InvalidData;
                            }
                            dist += @intCast(br.bitbuf & ((@as(u64, 1) << @as(u6, @intCast(dextra))) - 1));
                            br.bitbuf >>= @as(u6, @intCast(dextra));
                            br.bits -= dextra;
                        }

                        if (dist == 0 or dist > ob.len - history_start) return error.InvalidData;
                        if (length > ob.buf.len - ob.len) try ob.ensure(length);

                        const msrc_off = ob.len - dist;
                        if (dist == 1) {
                            @memset(ob.buf[ob.len .. ob.len + length], ob.buf[msrc_off]);
                        } else if (dist >= 8 and ob.len + length + 8 <= ob.buf.len) {
                            var copied: usize = 0;
                            while (copied < length) : (copied += 8) {
                                const chunk: [8]u8 = ob.buf[msrc_off + copied ..][0..8].*;
                                ob.buf[ob.len + copied ..][0..8].* = chunk;
                            }
                        } else if (dist >= length) {
                            @memcpy(ob.buf[ob.len .. ob.len + length], ob.buf[msrc_off .. msrc_off + length]);
                        } else {
                            for (0..length) |k| {
                                ob.buf[ob.len + k] = ob.buf[msrc_off + k];
                            }
                        }
                        ob.len += length;
                    }
                }
            }
        } else {
            return error.InvalidData; // btype == 3 reserved
        }

        if (bfinal != 0) break;
    }

    br.alignByte();
    if (out_consumed) |c| c.* = br.pos;
}

// ============================================================================
// Public Inflate / Zlib / Gzip Decompressors
// ============================================================================

pub fn inflateRawInto(src: []const u8, dst: []u8) !usize {
    var ob = InfOutBuf{
        .buf = dst,
        .max_out = dst.len,
        .growable = false,
    };
    try inflateCore(src, &ob, null);
    return ob.len;
}

pub fn inflateRaw(allocator: std.mem.Allocator, src: []const u8, max_out: usize) ![]u8 {
    var init_cap: usize = if (src.len < 1024) 4096 else src.len * 3;
    if (max_out > 0) {
        init_cap = @min(init_cap, max_out);
    } else if (init_cap < 64) {
        init_cap = 64;
    }
    const buf = try allocator.alloc(u8, init_cap);
    var ob = InfOutBuf{
        .allocator = allocator,
        .buf = buf,
        .max_out = max_out,
        .growable = true,
    };
    errdefer allocator.free(ob.buf);
    try inflateCore(src, &ob, null);
    return shrinkOwned(allocator, ob.buf, ob.len);
}

fn zlibCheckHeader(src: []const u8) bool {
    if (src.len < 6) return false;
    const cmf = src[0];
    const flg = src[1];
    if ((cmf & 0x0F) != 8) return false;
    if ((cmf >> 4) > 7) return false;
    if ((((@as(u32, cmf) << 8) | @as(u32, flg)) % 31) != 0) return false;
    if ((flg & 0x20) != 0) return false; // FDICT not supported
    return true;
}

fn zlibCheckTrailer(src: []const u8, consumed: usize, out: []const u8) bool {
    if (2 + consumed + 4 > src.len) return false;
    const expected = std.mem.readInt(u32, src[2 + consumed ..][0..4], .big);
    const actual = adler32(1, out);
    return actual == expected;
}

pub fn zlibDecompressInto(src: []const u8, dst: []u8) !usize {
    if (!zlibCheckHeader(src)) return error.InvalidHeader;
    var ob = InfOutBuf{
        .buf = dst,
        .max_out = dst.len,
        .growable = false,
    };
    var consumed: usize = 0;
    try inflateCore(src[2..], &ob, &consumed);
    if (!zlibCheckTrailer(src, consumed, ob.buf[0..ob.len])) return error.ChecksumMismatch;
    return ob.len;
}

pub fn zlibDecompress(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    if (!zlibCheckHeader(src)) return error.InvalidHeader;
    const init_cap: usize = if (src.len < 1024) 4096 else src.len * 3;
    const buf = try allocator.alloc(u8, init_cap);
    var ob = InfOutBuf{
        .allocator = allocator,
        .buf = buf,
        .max_out = 0,
        .growable = true,
    };
    errdefer allocator.free(ob.buf);
    var consumed: usize = 0;
    try inflateCore(src[2..], &ob, &consumed);
    if (!zlibCheckTrailer(src, consumed, ob.buf[0..ob.len])) return error.ChecksumMismatch;
    return shrinkOwned(allocator, ob.buf, ob.len);
}

pub fn gzipDecompress(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    if (src.len < 18) return error.InvalidHeader;
    const init_cap: usize = if (src.len < 1024) 4096 else src.len * 3;
    const buf = try allocator.alloc(u8, init_cap);
    var ob = InfOutBuf{
        .allocator = allocator,
        .buf = buf,
        .max_out = 0,
        .growable = true,
    };
    errdefer allocator.free(ob.buf);

    var pos: usize = 0;
    while (pos < src.len) {
        if (src.len - pos < 18) return error.InvalidHeader;
        if (src[pos] != 0x1F or src[pos + 1] != 0x8B or src[pos + 2] != 8) return error.InvalidHeader;
        const header_start = pos;
        const flg = src[pos + 3];
        if ((flg & 0xE0) != 0) return error.InvalidHeader;
        pos += 10;
        if ((flg & 0x04) != 0) { // FEXTRA
            if (src.len - pos < 2) return error.InvalidHeader;
            const xlen = std.mem.readInt(u16, src[pos..][0..2], .little);
            pos += 2;
            if (src.len - pos < xlen) return error.InvalidHeader;
            pos += xlen;
        }
        if ((flg & 0x08) != 0) { // FNAME
            while (pos < src.len and src[pos] != 0) pos += 1;
            if (pos >= src.len) return error.InvalidHeader;
            pos += 1;
        }
        if ((flg & 0x10) != 0) { // FCOMMENT
            while (pos < src.len and src[pos] != 0) pos += 1;
            if (pos >= src.len) return error.InvalidHeader;
            pos += 1;
        }
        if ((flg & 0x02) != 0) { // FHCRC
            if (src.len - pos < 2) return error.InvalidHeader;
            const expected = std.mem.readInt(u16, src[pos..][0..2], .little);
            if (@as(u16, @truncate(crc32(0, src[header_start..pos]))) != expected)
                return error.ChecksumMismatch;
            pos += 2;
        }

        const member_start = ob.len;
        var consumed: usize = 0;
        try inflateCore(src[pos..], &ob, &consumed);
        pos += consumed;
        if (src.len - pos < 8) return error.InvalidData;

        const exp_crc = std.mem.readInt(u32, src[pos..][0..4], .little);
        const exp_sz = std.mem.readInt(u32, src[pos + 4 ..][0..4], .little);
        pos += 8;

        const member_slice = ob.buf[member_start..ob.len];
        const act_crc = crc32(0, member_slice);
        if (act_crc != exp_crc or @as(u32, @truncate(member_slice.len)) != exp_sz)
            return error.ChecksumMismatch;
    }

    return shrinkOwned(allocator, ob.buf, ob.len);
}

// ============================================================================
// DEFLATE Compressor (Stored for level 0; LZ77 + Fixed Huffman + stored fallback)
// ============================================================================

const DefBitWriter = struct {
    allocator: std.mem.Allocator,
    buf: []u8,
    len: usize = 0,
    bitbuf: u64 = 0,
    bits: u32 = 0,

    fn init(allocator: std.mem.Allocator, init_cap_in: usize) !DefBitWriter {
        const cap = @max(init_cap_in, 64);
        return .{
            .allocator = allocator,
            .buf = try allocator.alloc(u8, cap),
        };
    }

    fn deinit(self: *DefBitWriter) void {
        self.allocator.free(self.buf);
    }

    fn grow(self: *DefBitWriter, need: usize) !void {
        if (self.len + need <= self.buf.len) return;
        var ncap = self.buf.len * 2;
        while (ncap < self.len + need) ncap *= 2;
        self.buf = try self.allocator.realloc(self.buf, ncap);
    }

    inline fn putBits(self: *DefBitWriter, val: u32, n: u5) !void {
        self.bitbuf |= @as(u64, val) << @as(u6, @intCast(self.bits));
        self.bits += n;
        if (self.bits >= 32) {
            if (self.len + 8 > self.buf.len) try self.grow(8);
            const lo: u32 = @truncate(self.bitbuf);
            std.mem.writeInt(u32, self.buf[self.len..][0..4], lo, .little);
            self.len += 4;
            self.bitbuf >>= 32;
            self.bits -= 32;
        }
    }

    fn flush(self: *DefBitWriter) !void {
        if (self.len + 8 > self.buf.len) try self.grow(8);
        while (self.bits > 0) {
            self.buf[self.len] = @truncate(self.bitbuf);
            self.len += 1;
            self.bitbuf >>= 8;
            self.bits = if (self.bits >= 8) (self.bits - 8) else 0;
        }
        self.bitbuf = 0;
    }

    inline fn putFixedLit(self: *DefBitWriter, sym: u32) !void {
        var code: u32 = undefined;
        var bit_len: u5 = undefined;
        if (sym <= 143) {
            code = 0x30 + sym;
            bit_len = 8;
        } else if (sym <= 255) {
            code = 0x190 + (sym - 144);
            bit_len = 9;
        } else if (sym <= 279) {
            code = sym - 256;
            bit_len = 7;
        } else {
            code = 0xC0 + (sym - 280);
            bit_len = 8;
        }
        try self.putBits(bitrevN(@intCast(code), bit_len), bit_len);
    }

    inline fn putFixedMatch(self: *DefBitWriter, length: u32, dist: u32) !void {
        // Length code (257..285)
        var li: u32 = 28;
        if (length < 258) {
            var lo: u32 = 0;
            var hi: u32 = 28;
            while (lo < hi) {
                const mid = (lo + hi + 1) >> 1;
                if (len_base[mid] <= length) lo = mid else hi = mid - 1;
            }
            li = lo;
        }
        try self.putFixedLit(257 + li);
        const lextra: u5 = @intCast(len_extra[li]);
        if (lextra > 0) try self.putBits(length - len_base[li], lextra);

        // Distance code (0..29)
        var lo: u32 = 0;
        var hi: u32 = 29;
        while (lo < hi) {
            const mid = (lo + hi + 1) >> 1;
            if (dist_base[mid] <= dist) lo = mid else hi = mid - 1;
        }
        const di = lo;
        try self.putBits(bitrevN(@intCast(di), 5), 5);
        const dextra: u5 = @intCast(dist_extra[di]);
        if (dextra > 0) try self.putBits(dist - dist_base[di], dextra);
    }
};

fn deflateStored(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    const nblocks: usize = if (src.len == 0) 1 else (src.len + 65534) / 65535;
    const total = src.len + nblocks * 5;
    const out = try allocator.alloc(u8, total);
    var pos: usize = 0;
    var opos: usize = 0;
    for (0..nblocks) |b| {
        const rem = src.len - pos;
        const blen: u16 = if (rem > 65535) 65535 else @intCast(rem);
        const last = (b + 1 == nblocks);
        out[opos] = if (last) 0x01 else 0x00;
        opos += 1;
        std.mem.writeInt(u16, out[opos..][0..2], blen, .little);
        opos += 2;
        std.mem.writeInt(u16, out[opos..][0..2], ~blen, .little);
        opos += 2;
        if (blen > 0) {
            @memcpy(out[opos .. opos + blen], src[pos .. pos + blen]);
            opos += blen;
            pos += blen;
        }
    }
    return out;
}

inline fn lzHash3(p: [*]const u8) u32 {
    const v: u32 = @as(u32, p[0]) | (@as(u32, p[1]) << 8) | (@as(u32, p[2]) << 16);
    return (v *% 2654435761) >> 17; // 15-bit hash (32768 buckets)
}

pub fn deflateRaw(allocator: std.mem.Allocator, src: []const u8, level: i32) ![]u8 {
    if (level <= 0 or src.len < 16 or src.len > 0x7FFF_FF00) {
        return deflateStored(allocator, src);
    }

    const hash_size: usize = 32768;
    const win_size: usize = 32768;
    const win_mask: usize = win_size - 1;
    const max_chain: u32 = if (level <= 2) 4 else if (level <= 6) 16 else 48;

    const head = try allocator.alloc(i32, hash_size);
    defer allocator.free(head);
    const prev = try allocator.alloc(i32, win_size);
    defer allocator.free(prev);
    @memset(head, -1);
    @memset(prev, -1);

    var bw = try DefBitWriter.init(allocator, src.len + 64);
    errdefer bw.deinit();

    // BFINAL=1, BTYPE=01 (Fixed Huffman) => bits 0b011 = 3
    try bw.putBits(3, 3);

    var pos: usize = 0;
    while (pos < src.len) {
        var best_len: u32 = 0;
        var best_dist: u32 = 0;
        if (pos + 3 <= src.len) {
            const h = lzHash3(src.ptr + pos);
            var cur = head[h];
            prev[pos & win_mask] = cur;
            head[h] = @intCast(pos);

            const max_len: usize = @min(src.len - pos, 258);
            var chain = max_chain;
            while (cur >= 0 and chain > 0) {
                chain -= 1;
                const cur_u: usize = @intCast(cur);
                const dist = pos - cur_u;
                if (dist == 0 or dist > win_size) break;
                const a = src[cur_u..];
                const b = src[pos..];
                if (a[best_len] == b[best_len] and a[0] == b[0] and a[1] == b[1] and a[2] == b[2]) {
                    var mlen: u32 = 3;
                    while (mlen < max_len and a[mlen] == b[mlen]) : (mlen += 1) {}
                    if (mlen > best_len) {
                        best_len = mlen;
                        best_dist = @intCast(dist);
                        if (best_len >= 128 or best_len == max_len) break;
                    }
                }
                const nxt = prev[cur_u & win_mask];
                if (nxt >= cur) break;
                cur = nxt;
            }
        }

        if (best_len >= 3) {
            try bw.putFixedMatch(best_len, best_dist);
            const end_pos = pos + best_len;
            var step_lim = end_pos;
            if (step_lim + 2 > src.len) {
                step_lim = if (src.len > 2) src.len - 2 else 0;
            }
            var p = pos + 1;
            while (p < step_lim) : (p += 1) {
                const h = lzHash3(src.ptr + p);
                prev[p & win_mask] = head[h];
                head[h] = @intCast(p);
            }
            pos = end_pos;
        } else {
            try bw.putFixedLit(src[pos]);
            pos += 1;
        }
    }

    try bw.putFixedLit(256); // EOB
    try bw.flush();

    // Fallback to stored block if fixed Huffman expanded the data
    const stored_sz = src.len + ((src.len + 65534) / 65535) * 5;
    if (bw.len > stored_sz) {
        bw.deinit();
        return deflateStored(allocator, src);
    }
    return shrinkOwned(allocator, bw.buf, bw.len);
}

pub fn zlibCompress(allocator: std.mem.Allocator, src: []const u8, level: i32) ![]u8 {
    const raw = try deflateRaw(allocator, src, level);
    defer allocator.free(raw);
    const total = 2 + raw.len + 4;
    const out = try allocator.alloc(u8, total);
    // CMF=0x78 (32K deflate), FLG=0x01 (fastest) or 0x9C (default); both satisfy (CMF*256+FLG)%31==0
    out[0] = 0x78;
    out[1] = if (level <= 0) 0x01 else 0x9C;
    @memcpy(out[2 .. 2 + raw.len], raw);
    const adler = adler32(1, src);
    std.mem.writeInt(u32, out[2 + raw.len ..][0..4], adler, .big);
    return out;
}

pub fn gzipCompress(allocator: std.mem.Allocator, src: []const u8, level: i32) ![]u8 {
    const raw = try deflateRaw(allocator, src, level);
    defer allocator.free(raw);
    const total = 10 + raw.len + 8;
    const out = try allocator.alloc(u8, total);
    out[0] = 0x1F;
    out[1] = 0x8B;
    out[2] = 0x08;
    out[3] = 0x00;
    out[4] = 0x00;
    out[5] = 0x00;
    out[6] = 0x00;
    out[7] = 0x00;
    out[8] = 0x00;
    out[9] = 0xFF;
    @memcpy(out[10 .. 10 + raw.len], raw);
    const crc = crc32(0, src);
    const isz: u32 = @truncate(src.len);
    const off = 10 + raw.len;
    std.mem.writeInt(u32, out[off..][0..4], crc, .little);
    std.mem.writeInt(u32, out[off + 4 ..][0..4], isz, .little);
    return out;
}

// ============================================================================
// Unit Tests
// ============================================================================

test "crc32 and adler32 standard vectors" {
    try std.testing.expectEqual(@as(u32, 0xCBF4_3926), crc32(0, "123456789"));
    try std.testing.expectEqual(@as(u32, 0x11E6_0398), adler32(1, "Wikipedia"));
    // Long buffer > NMAX (5552) to exercise multi-chunk SIMD Adler32 & slicing-by-8 CRC32
    var buf: [12000]u8 = undefined;
    for (&buf, 0..) |*b, idx| b.* = @truncate((idx * 37 + 13) ^ (idx >> 4));
    // Verify incremental CRC32 equals one-shot
    const c_all = crc32(0, &buf);
    const c_inc = crc32(crc32(0, buf[0..4099]), buf[4099..]);
    try std.testing.expectEqual(c_all, c_inc);
    // Verify incremental Adler32 equals one-shot
    const a_all = adler32(1, &buf);
    const a_inc = adler32(adler32(1, buf[0..5553]), buf[5553..]);
    try std.testing.expectEqual(a_all, a_inc);
}

test "deflate, zlib, and gzip round-trip" {
    const alloc = std.testing.allocator;
    // Build a mixed repetitive + pseudo-random payload
    var payload: [8192]u8 = undefined;
    for (0..4096) |idx| payload[idx] = "The quick brown fox jumps over the lazy dog. "[idx % 45];
    var rng: u32 = 0x1234_5678;
    for (4096..8192) |idx| {
        rng = rng *% 1664525 +% 1013904223;
        payload[idx] = @truncate(rng >> 24);
    }

    const levels = [_]i32{ 0, 1, 6, 9 };
    for (levels) |lvl| {
        // Raw deflate
        const raw_c = try deflateRaw(alloc, &payload, lvl);
        defer alloc.free(raw_c);
        const raw_d = try inflateRaw(alloc, raw_c, 0);
        defer alloc.free(raw_d);
        try std.testing.expectEqualSlices(u8, &payload, raw_d);

        var into_buf: [8192]u8 = undefined;
        const into_n = try inflateRawInto(raw_c, &into_buf);
        try std.testing.expectEqual(@as(usize, payload.len), into_n);
        try std.testing.expectEqualSlices(u8, &payload, into_buf[0..into_n]);

        // Zlib
        const z_c = try zlibCompress(alloc, &payload, lvl);
        defer alloc.free(z_c);
        const z_d = try zlibDecompress(alloc, z_c);
        defer alloc.free(z_d);
        try std.testing.expectEqualSlices(u8, &payload, z_d);

        const z_n = try zlibDecompressInto(z_c, &into_buf);
        try std.testing.expectEqual(@as(usize, payload.len), z_n);
        try std.testing.expectEqualSlices(u8, &payload, into_buf[0..z_n]);

        // Gzip
        const gz_c = try gzipCompress(alloc, &payload, lvl);
        defer alloc.free(gz_c);
        const gz_d = try gzipDecompress(alloc, gz_c);
        defer alloc.free(gz_d);
        try std.testing.expectEqualSlices(u8, &payload, gz_d);
    }

    // Empty input round-trip
    const empty_z = try zlibCompress(alloc, &.{}, 6);
    defer alloc.free(empty_z);
    const empty_d = try zlibDecompress(alloc, empty_z);
    defer alloc.free(empty_d);
    try std.testing.expectEqual(@as(usize, 0), empty_d.len);

    // Multi-member gzip round-trip
    const gz1 = try gzipCompress(alloc, "hello ", 6);
    defer alloc.free(gz1);
    const gz2 = try gzipCompress(alloc, "world!", 6);
    defer alloc.free(gz2);
    const combined = try std.mem.concat(alloc, u8, &.{ gz1, gz2 });
    defer alloc.free(combined);
    const multi_d = try gzipDecompress(alloc, combined);
    defer alloc.free(multi_d);
    try std.testing.expectEqualStrings("hello world!", multi_d);
}

test "dynamic huffman zlib and gzip header flags" {
    const alloc = std.testing.allocator;
    // Python zlib.compress level 9 output with BTYPE=2 (dynamic Huffman)
    const dyn_z = [_]u8{
        0x78, 0xda, 0x0d, 0xcb, 0x5b, 0x64, 0x96, 0x01, 0x00, 0x00, 0xd0, 0xef, 0xbf, 0x7d, 0xff, 0x55,
        0x26, 0xad, 0x4c, 0x92, 0x49, 0x6a, 0x93, 0x99, 0x99, 0x99, 0x56, 0x32, 0xc9, 0x24, 0xab, 0x64,
        0x92, 0x49, 0x5a, 0x17, 0x93, 0x99, 0xc9, 0x6a, 0x9b, 0x64, 0x92, 0xa4, 0x36, 0x33, 0x33, 0x99,
        0x54, 0x33, 0x93, 0xc9, 0x4c, 0x35, 0x99, 0x4c, 0x66, 0xba, 0x48, 0x92, 0x24, 0xab, 0x95, 0xcc,
        0x4c, 0xd2, 0xba, 0xc8, 0x24, 0x93, 0x9e, 0x3a, 0xe7, 0xfd, 0x04, 0xc9, 0x48, 0xea, 0x4c, 0x3a,
        0x96, 0x59, 0xcc, 0x26, 0x72, 0x0d, 0x41, 0x32, 0xf2, 0x2e, 0x9a, 0x8e, 0xed, 0x8d, 0x67, 0x13,
        0x4f, 0xc2, 0x20, 0x59, 0x95, 0x8a, 0xa6, 0xef, 0x65, 0xe2, 0xd9, 0xcd, 0xb9, 0x30, 0xb8, 0x19,
        0x49, 0x45, 0xf3, 0x63, 0x99, 0xf8, 0xd5, 0x44, 0x2e, 0x8c, 0x3a, 0x6d, 0xce, 0x77, 0xe7, 0xb8,
        0x33, 0xeb, 0xec, 0x77, 0x9e, 0x39, 0xdb, 0x9d, 0x71, 0xa7, 0xd8, 0x19, 0x74, 0xd6, 0x38, 0xdd,
        0x4e, 0xdc, 0xe9, 0x70, 0x7e, 0x3a, 0x27, 0x9d, 0x8f, 0xce, 0x01, 0xe7, 0xb9, 0xb3, 0xc3, 0x79,
        0xe0, 0x6c, 0x71, 0x86, 0x9c, 0x02, 0xa7, 0xc7, 0x09, 0x9d, 0x73, 0xce, 0x2f, 0xa7, 0xd1, 0xf9,
        0xe4, 0xd4, 0x39, 0x2f, 0x9c, 0x6a, 0x67, 0xc2, 0x29, 0x71, 0x86, 0x9d, 0xb5, 0x4e, 0xaf, 0x93,
        0x72, 0xce, 0x3b, 0x4b, 0xce, 0x29, 0x67, 0xce, 0x39, 0xe8, 0xbc, 0x74, 0x76, 0x3a, 0x0f, 0x9d,
        0x52, 0xe7, 0xb6, 0xb3, 0xce, 0xe9, 0x73, 0x32, 0x4e, 0xa7, 0xf3, 0xdb, 0x69, 0x72, 0xe6, 0x9d,
        0x43, 0xce, 0x2b, 0x67, 0x97, 0x33, 0xe9, 0x94, 0x39, 0x23, 0xce, 0x7a, 0xa7, 0xdf, 0xc9, 0x39,
        0x17, 0x9c, 0x3f, 0x4e, 0xb3, 0xb3, 0xe0, 0xd4, 0x3b, 0xaf, 0x9d, 0x1a, 0xe7, 0x91, 0x53, 0xee,
        0xdc, 0x71, 0x0a, 0x9d, 0x6b, 0xce, 0x0a, 0xe7, 0xa2, 0xb3, 0xec, 0xb4, 0x38, 0x9f, 0x9d, 0xc3,
        0xce, 0x1b, 0x67, 0xb7, 0x33, 0xe5, 0x54, 0x38, 0xa3, 0xce, 0x06, 0x67, 0xc0, 0xc9, 0x73, 0x2e,
        0x39, 0x7f, 0x9d, 0xd3, 0xce, 0x17, 0xe7, 0x88, 0xf3, 0xd6, 0xd9, 0xe3, 0x4c, 0x3b, 0x95, 0xce,
        0x98, 0xb3, 0xd1, 0xb9, 0xee, 0xac, 0x74, 0x2e, 0x3b, 0xff, 0x9c, 0x56, 0xe7, 0xab, 0x73, 0xd4,
        0x99, 0x71, 0x6a, 0x9d, 0xc7, 0xce, 0x56, 0xe7, 0xae, 0xb3, 0xc9, 0xb9, 0xe1, 0xac, 0x72, 0xae,
        0x38, 0x11, 0xe7, 0xac, 0xf3, 0xcd, 0x39, 0xe6, 0xbc, 0x77, 0xf6, 0x39, 0x4f, 0x9d, 0x6d, 0xce,
        0x7d, 0xa7, 0xc8, 0xb9, 0xe5, 0xac, 0x76, 0xba, 0x9c, 0x98, 0xd3, 0xee, 0xfc, 0x70, 0x4e, 0x38,
        0x1f, 0xc2, 0x20, 0xf9, 0x1f, 0x90, 0x4a, 0x53, 0x9e,
    };
    var expected: [600]u8 = undefined;
    for (&expected, 0..) |*b, idx| {
        b.* = @intCast(if ((idx % 4) != 0) ((idx * 7) % 13) else ((idx * 29) % 251));
    }
    const dec = try zlibDecompress(alloc, &dyn_z);
    defer alloc.free(dec);
    try std.testing.expectEqualSlices(u8, &expected, dec);

    // Enforce small max_out cleanly
    const raw_part = dyn_z[2 .. dyn_z.len - 4];
    try std.testing.expectError(error.OutputTooLarge, inflateRaw(alloc, raw_part, 32));

    // Gzip header with FEXTRA | FNAME | FCOMMENT | FHCRC flags
    const raw_hello = try deflateRaw(alloc, "pbrt-zig", 6);
    defer alloc.free(raw_hello);
    var gz: std.ArrayList(u8) = .empty;
    defer gz.deinit(alloc);
    try gz.appendSlice(alloc, &.{ 0x1F, 0x8B, 0x08, 0x1E, 0, 0, 0, 0, 0, 0xFF }); // FHCRC|FEXTRA|FNAME|FCOMMENT
    try gz.appendSlice(alloc, &.{ 2, 0, 'X', 'Y' }); // FEXTRA (xlen=2)
    try gz.appendSlice(alloc, "test.bin\x00"); // FNAME
    try gz.appendSlice(alloc, "comment\x00"); // FCOMMENT
    try gz.appendSlice(alloc, &.{ 0x0a, 0xf0 }); // FHCRC of the preceding 31 bytes
    try gz.appendSlice(alloc, raw_hello);
    var trailer: [8]u8 = undefined;
    std.mem.writeInt(u32, trailer[0..4], crc32(0, "pbrt-zig"), .little);
    std.mem.writeInt(u32, trailer[4..8], 8, .little);
    try gz.appendSlice(alloc, &trailer);

    const gz_dec = try gzipDecompress(alloc, gz.items);
    defer alloc.free(gz_dec);
    try std.testing.expectEqualStrings("pbrt-zig", gz_dec);
}

test "gzip member boundaries isolate optional headers, trailer checks and compression history" {
    const t = std.testing;
    const alloc = t.allocator;
    // Independent stored block with FEXTRA, FNAME, FCOMMENT and FHCRC.
    // Header CRC32 ends in f00a. The CRC32 of "pbrt-zig" is f3344780.
    const member = "\x1f\x8b\x08\x1e\x00\x00\x00\x00\x00\xff\x02\x00XY" ++
        "test.bin\x00comment\x00\x0a\xf0\x01\x08\x00\xf7\xffpbrt-zig" ++
        "\x80\x47\x34\xf3\x08\x00\x00\x00";
    const empty = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x03\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00";
    var bytes = (empty ++ member ++ empty).*;
    const data = try gzipDecompress(alloc, &bytes);
    defer alloc.free(data);
    try t.expectEqualStrings("pbrt-zig", data);
    const empty_data = try gzipDecompress(alloc, empty);
    defer alloc.free(empty_data);
    try t.expectEqual(0, empty_data.len);

    // Check each optional field, the header CRC itself, the data CRC and ISIZE.
    for ([_]usize{ 0, 2, 12, 14, 23, 31, 32, member.len - 8, member.len - 4 }) |offset| {
        bytes[empty.len + offset] ^= 1;
        defer bytes[empty.len + offset] ^= 1;
        try t.expectError(if (offset <= 2) error.InvalidHeader else error.ChecksumMismatch, gzipDecompress(alloc, &bytes));
    }
    for (1..member.len) |cut| {
        if (gzipDecompress(alloc, bytes[0 .. empty.len + cut])) |partial| {
            alloc.free(partial);
            return error.TruncatedMemberAccepted;
        } else |err| switch (err) {
            error.InvalidHeader, error.InvalidData => {},
            else => return err,
        }
    }

    // The next raw stream was compressed with a preset dictionary "pbrt-zig".
    // No gzip member may use the preceding member as its dictionary.
    const dependent = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x2b\x80\xd2\x00" ++
        "\x80\x47\x34\xf3\x08\x00\x00\x00";
    try t.expectError(error.InvalidData, gzipDecompress(alloc, member ++ dependent));
    try t.expectError(error.InvalidData, gzipDecompress(alloc, member ++ dependent ++ empty));
}
