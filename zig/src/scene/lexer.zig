// zig/src/scene/lexer.zig — Zero-CRT Zig 0.17.1 PBRT-v4 Streaming/Mmap Lexer & Fast #556 Number Parsers.
// Ported faithfully from c/src/scene/lexer.c and c/src/scene/parser.h.
// Supports zero-copy mmap scanning, transparent .pbrt.gz decompression, stdin ("-"),
// UTF-16 BOM rejection, UTF-8 BOM skipping, strict #556 number validation (exact INT32_MIN/INT64_MIN,
// rejecting bare +/-/./1e+/trailing junk), and high-throughput direct float/int array scanners.
const std = @import("std");
const types = @import("../sys/types.zig");
const number = @import("number.zig");
const fs = @import("../sys/fs.zig");
const deflate = @import("../codec/deflate.zig");

pub const Float = types.Float;

// ============================================================================
// 1. Source Locations & Structured Error Reporting (ISS-33 safe owned buffers)
// ============================================================================

pub const FileLoc = struct {
    filename: []const u8 = "",
    line: u32 = 1,
    column: u32 = 1,
};

pub const ParseError = struct {
    has_error: bool = false,
    line: u32 = 0,
    column: u32 = 0,
    filename_buf: [512]u8 = @splat(0),
    filename_len: usize = 0,
    message_buf: [512]u8 = @splat(0),
    message_len: usize = 0,

    pub fn filename(self: *const ParseError) []const u8 {
        return self.filename_buf[0..self.filename_len];
    }

    pub fn message(self: *const ParseError) []const u8 {
        return self.message_buf[0..self.message_len];
    }

    pub fn loc(self: *const ParseError) FileLoc {
        return .{
            .filename = self.filename(),
            .line = self.line,
            .column = self.column,
        };
    }

    pub fn reset(self: *ParseError) void {
        self.has_error = false;
        self.line = 0;
        self.column = 0;
        self.filename_len = 0;
        self.filename_buf[0] = 0;
        self.message_len = 0;
        self.message_buf[0] = 0;
    }

    pub fn setLoc(self: *ParseError, fl: FileLoc) void {
        self.line = fl.line;
        self.column = fl.column;
        if (fl.filename.len > 0) {
            const n = @min(fl.filename.len, self.filename_buf.len - 1);
            // Safe even when fl.filename aliases self.filename_buf (ISS-33)
            const dst_ptr: [*]const u8 = &self.filename_buf;
            if (fl.filename.ptr != dst_ptr) {
                @memcpy(self.filename_buf[0..n], fl.filename[0..n]);
            }
            self.filename_buf[n] = 0;
            self.filename_len = n;
        } else {
            self.filename_buf[0] = 0;
            self.filename_len = 0;
        }
    }

    pub fn setError(self: *ParseError, fl: FileLoc, comptime fmt: []const u8, args: anytype) void {
        self.has_error = true;
        self.setLoc(fl);
        var w = std.Io.Writer.fixed(self.message_buf[0 .. self.message_buf.len - 1]);
        w.print(fmt, args) catch {};
        self.message_len = w.end;
        self.message_buf[w.end] = 0;
    }

    pub fn copyFrom(self: *ParseError, src: *const ParseError) void {
        if (self == src) return;
        self.* = src.*;
    }
};

// ============================================================================
// 2. Character Classification Table
// ============================================================================

const CH_WS: u8 = 1 << 0; // ' ', '\t', '\n', '\r'
const CH_DELIM: u8 = 1 << 1; // WS | '[' | ']' | '"' | '#'

const char_cls: [256]u8 = blk: {
    var tbl: [256]u8 = @splat(0);
    tbl[' '] = CH_WS | CH_DELIM;
    tbl['\t'] = CH_WS | CH_DELIM;
    tbl['\n'] = CH_WS | CH_DELIM;
    tbl['\r'] = CH_WS | CH_DELIM;
    tbl['['] = CH_DELIM;
    tbl[']'] = CH_DELIM;
    tbl['"'] = CH_DELIM;
    tbl['#'] = CH_DELIM;
    break :blk tbl;
};

pub inline fn isWsByte(c: u8) bool {
    return (char_cls[c] & CH_WS) != 0;
}

pub inline fn isDelimByte(c: u8) bool {
    return (char_cls[c] & CH_DELIM) != 0;
}

pub fn tokenSnippet(s: []const u8) []const u8 {
    return if (s.len <= 64) s else s[0..64];
}

// ============================================================================
// 3. Token & Streaming / Mmap Lexer
// ============================================================================

pub const TokenKind = enum(u8) {
    eof = 0,
    ident = 1, // unquoted directive, identifier, number, or true/false
    string = 2, // quoted string (dequoted content in slice)
    lbrack = 3, // '['
    rbrack = 4, // ']'
    comment = 5, // '#...' (emitted only when emit_comments == true)
    err = 6, // lex error (details in lex.err)
};

pub const Token = struct {
    kind: TokenKind = .eof,
    slice: []const u8 = "",
    loc: FileLoc = .{},

    pub inline fn eql(self: Token, lit: []const u8) bool {
        return std.mem.eql(u8, self.slice, lit);
    }
};

pub const SrcKind = enum(u8) {
    borrowed = 0, // caller owns buffer
    mapped = 1, // closed via fs.MappedFile.close()
    heap = 2, // freed via allocator.free()
};

pub const OpenError = error{
    OpenFailed,
    GzipFailed,
    UnsupportedEncoding,
    OutOfMemory,
};

pub const Lexer = struct {
    allocator: std.mem.Allocator,
    buf: []const u8 = "",
    pos: usize = 0,
    line_start: usize = 0,
    line: u32 = 1,
    filename: []const u8 = "",
    owns_filename: bool = false,
    emit_comments: bool = false,
    src_kind: SrcKind = .borrowed,
    mapped: ?fs.MappedFile = null,

    // 1-token lookahead / unget buffer
    has_peek: bool = false,
    peek_tok: Token = .{},

    // Scratch buffer for unescaping quoted strings
    scratch: []u8 = &.{},

    // Last lexer error
    err: ParseError = .{},

    pub inline fn locAt(self: *const Lexer, offset: usize) FileLoc {
        return .{
            .filename = self.filename,
            .line = self.line,
            .column = @intCast((offset - self.line_start) + 1),
        };
    }

    fn checkBom(self: *Lexer, out_err: ?*ParseError) bool {
        if (self.buf.len >= 2) {
            const b0 = self.buf[0];
            const b1 = self.buf[1];
            if ((b0 == 0xFE and b1 == 0xFF) or (b0 == 0xFF and b1 == 0xFE)) {
                const fl = FileLoc{ .filename = self.filename, .line = 1, .column = 1 };
                self.err.setError(fl, "{s}: UTF-16 encoding is not supported by pbrt", .{self.filename});
                if (out_err) |oe| oe.copyFrom(&self.err);
                return false;
            }
            if (self.buf.len >= 3 and b0 == 0xEF and b1 == 0xBB and self.buf[2] == 0xBF) {
                // Skip UTF-8 BOM transparently
                self.pos = 3;
                self.line_start = 3;
            }
        }
        return true;
    }

    fn scratchEnsure(self: *Lexer, need: usize) bool {
        if (need <= self.scratch.len) return true;
        var ncap: usize = if (self.scratch.len > 0) self.scratch.len * 2 else 256;
        while (ncap < need) ncap *= 2;
        if (self.scratch.len == 0) {
            self.scratch = self.allocator.alloc(u8, ncap) catch return false;
        } else {
            self.scratch = self.allocator.realloc(self.scratch, ncap) catch return false;
        }
        return true;
    }

    /// Initialize lexer over an in-memory buffer (borrowed; caller keeps `src` and `filename` alive).
    pub fn initMemory(
        allocator: std.mem.Allocator,
        src: []const u8,
        filename: []const u8,
        out_err: ?*ParseError,
    ) OpenError!Lexer {
        var lex = Lexer{
            .allocator = allocator,
            .buf = src,
            .pos = 0,
            .line_start = 0,
            .line = 1,
            .filename = if (filename.len > 0) filename else "<string>",
            .owns_filename = false,
            .src_kind = .borrowed,
        };
        if (!lex.checkBom(out_err)) {
            return error.UnsupportedEncoding;
        }
        return lex;
    }

    /// Open plain `.pbrt`, `.pbrt.gz` (transparent gzip decompression), or `"-"` (stdin).
    pub fn openFile(
        allocator: std.mem.Allocator,
        path: []const u8,
        out_err: ?*ParseError,
    ) OpenError!Lexer {
        if (path.len == 0) {
            if (out_err) |oe| oe.setError(.{ .filename = "<null>", .line = 1, .column = 1 }, "empty filename", .{});
            return error.OpenFailed;
        }

        if (std.mem.eql(u8, path, "-")) {
            const data = fs.readStdinAlloc(allocator) catch {
                if (out_err) |oe| oe.setError(.{ .filename = "<stdin>", .line = 1, .column = 1 }, "failed to read stdin", .{});
                return error.OpenFailed;
            };
            const fn_copy = allocator.dupe(u8, "<stdin>") catch {
                allocator.free(data);
                return error.OutOfMemory;
            };
            var lex = Lexer{
                .allocator = allocator,
                .buf = data,
                .pos = 0,
                .line_start = 0,
                .line = 1,
                .filename = fn_copy,
                .owns_filename = true,
                .src_kind = .heap,
            };
            if (!lex.checkBom(out_err)) {
                lex.deinit();
                return error.UnsupportedEncoding;
            }
            return lex;
        }

        var mapped = fs.MappedFile.open(allocator, path) catch {
            if (out_err) |oe| oe.setError(.{ .filename = path, .line = 1, .column = 1 }, "{s}: unable to open file", .{path});
            return error.OpenFailed;
        };

        const is_gz = fs.endsWithIgnoreCase(path, ".gz") or
            (mapped.data.len >= 2 and mapped.data[0] == 0x1F and mapped.data[1] == 0x8B);

        var lex = Lexer{
            .allocator = allocator,
            .pos = 0,
            .line_start = 0,
            .line = 1,
        };

        if (is_gz) {
            const decomp = deflate.gzipDecompress(allocator, mapped.data) catch {
                mapped.close();
                if (out_err) |oe| oe.setError(.{ .filename = path, .line = 1, .column = 1 }, "{s}: gzip decompression failed", .{path});
                return error.GzipFailed;
            };
            mapped.close();
            lex.buf = decomp;
            lex.src_kind = .heap;
        } else {
            lex.buf = mapped.data;
            lex.mapped = mapped;
            lex.src_kind = .mapped;
        }

        lex.filename = allocator.dupe(u8, path) catch {
            lex.deinit();
            return error.OutOfMemory;
        };
        lex.owns_filename = true;

        if (!lex.checkBom(out_err)) {
            lex.deinit();
            return error.UnsupportedEncoding;
        }
        return lex;
    }

    pub fn deinit(self: *Lexer) void {
        switch (self.src_kind) {
            .borrowed => {},
            .mapped => {
                if (self.mapped) |*m| m.close();
                self.mapped = null;
            },
            .heap => {
                if (self.buf.len > 0) {
                    self.allocator.free(@constCast(self.buf));
                }
            },
        }
        if (self.owns_filename and self.filename.len > 0) {
            self.allocator.free(@constCast(self.filename));
        }
        if (self.scratch.len > 0) {
            self.allocator.free(self.scratch);
        }
        self.buf = "";
        self.pos = 0;
        self.line_start = 0;
        self.line = 1;
        self.filename = "";
        self.owns_filename = false;
        self.src_kind = .borrowed;
        self.has_peek = false;
        self.scratch = &.{};
    }

    pub fn next(self: *Lexer) Token {
        if (self.has_peek) {
            self.has_peek = false;
            return self.peek_tok;
        }

        const buf = self.buf;
        const end = buf.len;
        var p = self.pos;

        while (true) {
            // Fast skip whitespace
            while (p < end) {
                const c = buf[p];
                if (!isWsByte(c)) break;
                p += 1;
                if (c == '\n') {
                    self.line += 1;
                    self.line_start = p;
                }
            }

            if (p >= end) {
                self.pos = end;
                return .{
                    .kind = .eof,
                    .slice = "",
                    .loc = self.locAt(end),
                };
            }

            const tok_start = p;
            const loc = self.locAt(tok_start);
            const ch = buf[p];
            p += 1;

            if (ch == '#') {
                while (p < end and buf[p] != '\n' and buf[p] != '\r') {
                    p += 1;
                }
                if (self.emit_comments) {
                    self.pos = p;
                    return .{
                        .kind = .comment,
                        .slice = buf[tok_start..p],
                        .loc = loc,
                    };
                }
                continue;
            }

            if (ch == '[') {
                self.pos = p;
                return .{ .kind = .lbrack, .slice = buf[tok_start..p], .loc = loc };
            }
            if (ch == ']') {
                self.pos = p;
                return .{ .kind = .rbrack, .slice = buf[tok_start..p], .loc = loc };
            }

            if (ch == '"') {
                const str_start = p;
                var has_escape = false;
                while (p < end) {
                    const c = buf[p];
                    if (c == '"') {
                        const str_end = p;
                        p += 1; // consume closing '"'
                        self.pos = p;
                        if (!has_escape) {
                            return .{
                                .kind = .string,
                                .slice = buf[str_start..str_end],
                                .loc = loc,
                            };
                        }
                        // Decode escape sequences into self.scratch
                        const raw_len = str_end - str_start;
                        if (!self.scratchEnsure(raw_len + 1)) {
                            self.err.setError(loc, "out of memory decoding string", .{});
                            return .{ .kind = .err, .loc = loc };
                        }
                        var out_n: usize = 0;
                        var q = str_start;
                        while (q < str_end) : (q += 1) {
                            if (buf[q] != '\\') {
                                self.scratch[out_n] = buf[q];
                                out_n += 1;
                            } else {
                                q += 1;
                                if (q >= str_end) {
                                    self.err.setError(loc, "premature EOF", .{});
                                    return .{ .kind = .err, .loc = loc };
                                }
                                const decoded = decodeEscape(buf[q]) orelse {
                                    self.err.setError(loc, "unexpected escaped character '{c}'", .{buf[q]});
                                    return .{ .kind = .err, .loc = loc };
                                };
                                self.scratch[out_n] = decoded;
                                out_n += 1;
                            }
                        }
                        self.scratch[out_n] = 0;
                        return .{
                            .kind = .string,
                            .slice = self.scratch[0..out_n],
                            .loc = loc,
                        };
                    }
                    if (c == '\n') {
                        self.pos = p;
                        self.err.setError(loc, "unterminated string", .{});
                        return .{ .kind = .err, .loc = loc };
                    }
                    if (c == '\\') {
                        has_escape = true;
                        p += 1;
                        if (p >= end) {
                            self.pos = end;
                            self.err.setError(loc, "premature EOF", .{});
                            return .{ .kind = .err, .loc = loc };
                        }
                        if (buf[p] == '\n') {
                            self.pos = p;
                            self.err.setError(loc, "unterminated string", .{});
                            return .{ .kind = .err, .loc = loc };
                        }
                        p += 1;
                        continue;
                    }
                    p += 1;
                }
                self.pos = end;
                self.err.setError(loc, "premature EOF", .{});
                return .{ .kind = .err, .loc = loc };
            }

            // Regular identifier or numeric token
            while (p < end and !isDelimByte(buf[p])) {
                p += 1;
            }
            self.pos = p;
            return .{
                .kind = .ident,
                .slice = buf[tok_start..p],
                .loc = loc,
            };
        }
    }

    pub fn peek(self: *Lexer) Token {
        if (!self.has_peek) {
            self.peek_tok = self.next();
            self.has_peek = true;
        }
        return self.peek_tok;
    }

    pub fn unget(self: *Lexer, tok: Token) void {
        self.peek_tok = tok;
        self.has_peek = true;
    }

    // ========================================================================
    // High-Throughput Zero-Copy Direct Numeric Array Scanners
    // (called after '[' has been consumed, when !emit_comments and !has_peek)
    // ========================================================================

    pub fn scanFloatArray(
        self: *Lexer,
        arena_alloc: std.mem.Allocator,
        start_loc: FileLoc,
        out_err: ?*ParseError,
    ) ?[]Float {
        const stack_cap: usize = 256;
        var stack_buf: [stack_cap]Float = undefined;
        var heap_buf: []Float = &.{};
        defer if (heap_buf.len > 0) self.allocator.free(heap_buf);

        var cur_buf: []Float = &stack_buf;
        var cnt: usize = 0;

        const buf = self.buf;
        const end = buf.len;
        var p = self.pos;

        while (true) {
            // Skip whitespace & comments directly
            while (p < end) {
                const c = buf[p];
                if (isWsByte(c)) {
                    p += 1;
                    if (c == '\n') {
                        self.line += 1;
                        self.line_start = p;
                    }
                    continue;
                }
                if (c == '#') {
                    p += 1;
                    while (p < end and buf[p] != '\n' and buf[p] != '\r') {
                        p += 1;
                    }
                    continue;
                }
                break;
            }

            if (p >= end) {
                self.pos = end;
                if (out_err) |oe| oe.setError(start_loc, "premature EOF before closing ']'", .{});
                return null;
            }

            if (buf[p] == ']') {
                p += 1;
                self.pos = p;
                break;
            }

            const tloc = self.locAt(p);
            if (buf[p] == '"' or buf[p] == '[') {
                self.pos = p;
                if (out_err) |oe| oe.setError(tloc, "expected floating-point value", .{});
                return null;
            }

            const ts = p;
            while (p < end and !isDelimByte(buf[p])) {
                p += 1;
            }
            const tslice = buf[ts..p];

            const val = parseFloat(tslice) orelse {
                self.pos = p;
                if (out_err) |oe| oe.setError(tloc, "\"{s}\": expected floating-point value", .{tokenSnippet(tslice)});
                return null;
            };

            if (cnt == cur_buf.len) {
                const ncap = cur_buf.len * 2;
                if (ncap <= cur_buf.len or ncap > (@as(usize, 1) << 29)) {
                    if (out_err) |oe| oe.setError(tloc, "float array too large", .{});
                    return null;
                }
                if (heap_buf.len == 0) {
                    heap_buf = self.allocator.alloc(Float, ncap) catch {
                        if (out_err) |oe| oe.setError(tloc, "out of memory growing float array", .{});
                        return null;
                    };
                    @memcpy(heap_buf[0..cnt], stack_buf[0..cnt]);
                } else {
                    heap_buf = self.allocator.realloc(heap_buf, ncap) catch {
                        if (out_err) |oe| oe.setError(tloc, "out of memory growing float array", .{});
                        return null;
                    };
                }
                cur_buf = heap_buf;
            }
            cur_buf[cnt] = val;
            cnt += 1;
        }

        if (cnt == 0) {
            if (out_err) |oe| oe.setError(start_loc, "empty floating-point parameter array", .{});
            return null;
        }

        const final_arr = arena_alloc.alloc(Float, cnt) catch {
            if (out_err) |oe| oe.setError(start_loc, "out of memory allocating float array in arena", .{});
            return null;
        };
        @memcpy(final_arr, cur_buf[0..cnt]);
        return final_arr;
    }

    pub fn scanIntArray(
        self: *Lexer,
        arena_alloc: std.mem.Allocator,
        start_loc: FileLoc,
        out_err: ?*ParseError,
    ) ?[]i32 {
        const stack_cap: usize = 256;
        var stack_buf: [stack_cap]i32 = undefined;
        var heap_buf: []i32 = &.{};
        defer if (heap_buf.len > 0) self.allocator.free(heap_buf);

        var cur_buf: []i32 = &stack_buf;
        var cnt: usize = 0;

        const buf = self.buf;
        const end = buf.len;
        var p = self.pos;

        while (true) {
            while (p < end) {
                const c = buf[p];
                if (isWsByte(c)) {
                    p += 1;
                    if (c == '\n') {
                        self.line += 1;
                        self.line_start = p;
                    }
                    continue;
                }
                if (c == '#') {
                    p += 1;
                    while (p < end and buf[p] != '\n' and buf[p] != '\r') {
                        p += 1;
                    }
                    continue;
                }
                break;
            }

            if (p >= end) {
                self.pos = end;
                if (out_err) |oe| oe.setError(start_loc, "premature EOF before closing ']'", .{});
                return null;
            }

            if (buf[p] == ']') {
                p += 1;
                self.pos = p;
                break;
            }

            const tloc = self.locAt(p);
            if (buf[p] == '"' or buf[p] == '[') {
                self.pos = p;
                if (out_err) |oe| oe.setError(tloc, "expected integer value", .{});
                return null;
            }

            const ts = p;
            while (p < end and !isDelimByte(buf[p])) {
                p += 1;
            }
            const tslice = buf[ts..p];

            const val = parseI32(tslice) orelse {
                self.pos = p;
                if (out_err) |oe| oe.setError(tloc, "\"{s}\": expected 32-bit integer value", .{tokenSnippet(tslice)});
                return null;
            };

            if (cnt == cur_buf.len) {
                const ncap = cur_buf.len * 2;
                if (ncap <= cur_buf.len or ncap > (@as(usize, 1) << 29)) {
                    if (out_err) |oe| oe.setError(tloc, "integer array too large", .{});
                    return null;
                }
                if (heap_buf.len == 0) {
                    heap_buf = self.allocator.alloc(i32, ncap) catch {
                        if (out_err) |oe| oe.setError(tloc, "out of memory growing integer array", .{});
                        return null;
                    };
                    @memcpy(heap_buf[0..cnt], stack_buf[0..cnt]);
                } else {
                    heap_buf = self.allocator.realloc(heap_buf, ncap) catch {
                        if (out_err) |oe| oe.setError(tloc, "out of memory growing integer array", .{});
                        return null;
                    };
                }
                cur_buf = heap_buf;
            }
            cur_buf[cnt] = val;
            cnt += 1;
        }

        if (cnt == 0) {
            if (out_err) |oe| oe.setError(start_loc, "empty integer parameter array", .{});
            return null;
        }

        const final_arr = arena_alloc.alloc(i32, cnt) catch {
            if (out_err) |oe| oe.setError(start_loc, "out of memory allocating integer array in arena", .{});
            return null;
        };
        @memcpy(final_arr, cur_buf[0..cnt]);
        return final_arr;
    }
};

fn decodeEscape(ch: u8) ?u8 {
    return switch (ch) {
        'b' => '\x08',
        'f' => '\x0c',
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        '\\' => '\\',
        '\'' => '\'',
        '"' => '"',
        else => null,
    };
}

// ============================================================================
// 4. Strict #556 Integer & Floating-Point Parsers
// ============================================================================

/// Strict 32-bit signed integer parser (handles exact INT32_MIN, rejects bare +/- and junk).
pub fn parseI32(s: []const u8) ?i32 {
    if (s.len == 0) return null;
    var idx: usize = 0;
    var neg = false;
    if (s[idx] == '-') {
        neg = true;
        idx += 1;
    } else if (s[idx] == '+') {
        idx += 1;
    }
    if (idx >= s.len) return null;

    const max_mag: u64 = if (neg) 2147483648 else 2147483647;
    var val: u64 = 0;
    while (idx < s.len) : (idx += 1) {
        const d: u8 = s[idx] -% '0';
        if (d >= 10) return null;
        if (val > (max_mag - @as(u64, d)) / 10) return null;
        val = val * 10 + @as(u64, d);
    }
    if (neg) {
        if (val == 2147483648) return std.math.minInt(i32);
        return -@as(i32, @intCast(val));
    }
    return @intCast(val);
}

/// Strict 64-bit signed integer parser (handles exact INT64_MIN, rejects bare +/- and junk).
pub fn parseI64(s: []const u8) ?i64 {
    if (s.len == 0) return null;
    var idx: usize = 0;
    var neg = false;
    if (s[idx] == '-') {
        neg = true;
        idx += 1;
    } else if (s[idx] == '+') {
        idx += 1;
    }
    if (idx >= s.len) return null;

    const min_mag: u64 = @as(u64, std.math.maxInt(i64)) + 1;
    const max_mag: u64 = if (neg) min_mag else @as(u64, std.math.maxInt(i64));
    var val: u64 = 0;
    while (idx < s.len) : (idx += 1) {
        const d: u8 = s[idx] -% '0';
        if (d >= 10) return null;
        if (val > (max_mag - @as(u64, d)) / 10) return null;
        val = val * 10 + @as(u64, d);
    }
    if (neg) {
        if (val == min_mag) return std.math.minInt(i64);
        return -@as(i64, @intCast(val));
    }
    return @intCast(val);
}

/// Strict #556 IEEE-754 double parser with Clinger fast path and exact fallback.
/// Rejects bare +, -, ., +., -., 1e, 1e+, 1e-, trailing junk, inf, nan, true/false.
pub fn parseF64(s: []const u8) ?f64 {
    return number.parse(f64, s, false);
}

/// Strict #556 parser targeting the active renderer precision.
pub fn parseFloat(s: []const u8) ?Float {
    return number.parse(Float, s, false);
}

/// CLI arguments additionally permit hexadecimal numbers and check range.
pub fn parseCliFloat(s: []const u8) ?Float {
    return number.parse(Float, s, true);
}

test "number submodule tests" {
    _ = number;
}

// ============================================================================
// 5. Unit Tests
// ============================================================================

test "lexer basics, comments, escapes, BOMs, and errors" {
    const t = std.testing;
    const alloc = t.allocator;

    // Tightly packed tokens, comments, escapes
    const src = "Shape\"sphere\" # foo bar [\n\"float radius\\\"\\\\\\n\\t\" [1]\n";
    var err: ParseError = .{};
    var lex = try Lexer.initMemory(alloc, src, "mem.pbrt", &err);
    defer lex.deinit();
    lex.emit_comments = true;

    var tok = lex.next();
    try t.expectEqual(TokenKind.ident, tok.kind);
    try t.expect(tok.eql("Shape"));
    try t.expectEqual(@as(u32, 1), tok.loc.line);
    try t.expectEqual(@as(u32, 1), tok.loc.column);

    tok = lex.next();
    try t.expectEqual(TokenKind.string, tok.kind);
    try t.expect(tok.eql("sphere"));
    try t.expectEqual(@as(u32, 1), tok.loc.line);
    try t.expectEqual(@as(u32, 6), tok.loc.column);

    tok = lex.next();
    try t.expectEqual(TokenKind.comment, tok.kind);
    try t.expect(tok.eql("# foo bar ["));

    tok = lex.next();
    try t.expectEqual(TokenKind.string, tok.kind);
    try t.expect(tok.eql("float radius\"\\\n\t"));
    try t.expectEqual(@as(u32, 2), tok.loc.line);
    try t.expectEqual(@as(u32, 1), tok.loc.column);

    tok = lex.next();
    try t.expectEqual(TokenKind.lbrack, tok.kind);
    tok = lex.next();
    try t.expectEqual(TokenKind.ident, tok.kind);
    try t.expect(tok.eql("1"));
    tok = lex.next();
    try t.expectEqual(TokenKind.rbrack, tok.kind);
    tok = lex.next();
    try t.expectEqual(TokenKind.eof, tok.kind);

    // Unterminated string at newline
    {
        var l2 = try Lexer.initMemory(alloc, "Shape \"sphere\n\"", "bad1.pbrt", &err);
        defer l2.deinit();
        try t.expectEqual(TokenKind.ident, l2.next().kind);
        try t.expectEqual(TokenKind.err, l2.next().kind);
        try t.expect(std.mem.indexOf(u8, l2.err.message(), "unterminated") != null);
    }

    // Premature EOF after backslash
    {
        var l2 = try Lexer.initMemory(alloc, "\"abc\\", "bad2.pbrt", &err);
        defer l2.deinit();
        try t.expectEqual(TokenKind.err, l2.next().kind);
        try t.expect(std.mem.indexOf(u8, l2.err.message(), "premature EOF") != null);
    }

    // Invalid escape sequence
    {
        var l2 = try Lexer.initMemory(alloc, "\"abc\\z\"", "bad3.pbrt", &err);
        defer l2.deinit();
        try t.expectEqual(TokenKind.err, l2.next().kind);
        try t.expect(std.mem.indexOf(u8, l2.err.message(), "escaped") != null);
    }

    // UTF-16LE and UTF-16BE BOM rejection (ISS-33: owned filename survives)
    {
        const utf16_le = [_]u8{ 0xFF, 0xFE, 'A', 0 };
        err.reset();
        try t.expectError(error.UnsupportedEncoding, Lexer.initMemory(alloc, &utf16_le, "u16le.pbrt", &err));
        try t.expect(err.has_error);
        try t.expect(std.mem.indexOf(u8, err.message(), "UTF-16") != null);
        try t.expectEqualStrings("u16le.pbrt", err.filename());

        const utf16_be = [_]u8{ 0xFE, 0xFF, 0, 'A' };
        err.reset();
        try t.expectError(error.UnsupportedEncoding, Lexer.initMemory(alloc, &utf16_be, "u16be.pbrt", &err));
        try t.expect(err.has_error);
        try t.expectEqualStrings("u16be.pbrt", err.filename());

        // Self-alias setLoc & overlong filename truncation (ISS-33)
        err.setLoc(err.loc());
        try t.expectEqualStrings("u16be.pbrt", err.filename());
        const long_name: [600]u8 = @splat('a');
        err.setLoc(.{ .filename = &long_name, .line = 7, .column = 3 });
        try t.expectEqual(@as(usize, 511), err.filename().len);
    }

    // UTF-8 BOM skipping
    {
        const utf8_bom = "\xEF\xBB\xBFWorldBegin";
        var l2 = try Lexer.initMemory(alloc, utf8_bom, "u8.pbrt", &err);
        defer l2.deinit();
        const wtok = l2.next();
        try t.expectEqual(TokenKind.ident, wtok.kind);
        try t.expect(wtok.eql("WorldBegin"));
        try t.expectEqual(@as(u32, 1), wtok.loc.line);
        try t.expectEqual(@as(u32, 1), wtok.loc.column);
    }
}

test "strict #556 i32, i64, and f64 parsers" {
    const t = std.testing;

    // i32 exact boundaries
    try t.expectEqual(@as(?i32, std.math.minInt(i32)), parseI32("-2147483648"));
    try t.expectEqual(@as(?i32, std.math.maxInt(i32)), parseI32("2147483647"));
    try t.expectEqual(@as(?i32, std.math.maxInt(i32)), parseI32("+2147483647"));
    try t.expectEqual(@as(?i32, 0), parseI32("0"));
    try t.expectEqual(@as(?i32, 0), parseI32("-0"));
    try t.expectEqual(@as(?i32, 42), parseI32("000000000000000000042"));
    try t.expectEqual(@as(?i32, null), parseI32("2147483648"));
    try t.expectEqual(@as(?i32, null), parseI32("-2147483649"));
    try t.expectEqual(@as(?i32, null), parseI32("+"));
    try t.expectEqual(@as(?i32, null), parseI32("-"));
    try t.expectEqual(@as(?i32, null), parseI32(""));
    try t.expectEqual(@as(?i32, null), parseI32("1.5"));
    try t.expectEqual(@as(?i32, null), parseI32("1e2"));
    try t.expectEqual(@as(?i32, null), parseI32("12a"));

    // i64 exact boundaries
    try t.expectEqual(@as(?i64, std.math.minInt(i64)), parseI64("-9223372036854775808"));
    try t.expectEqual(@as(?i64, std.math.maxInt(i64)), parseI64("9223372036854775807"));
    try t.expectEqual(@as(?i64, null), parseI64("9223372036854775808"));
    try t.expectEqual(@as(?i64, null), parseI64("-9223372036854775809"));
    try t.expectEqual(@as(?i64, null), parseI64("+"));
    try t.expectEqual(@as(?i64, null), parseI64("-"));

    // f64 valid edge cases
    try t.expectEqual(@as(?f64, 0.0), parseF64("0"));
    const neg0 = parseF64("-0.0").?;
    try t.expectEqual(@as(u64, 1), types.f64ToU64(neg0) >> 63);
    try t.expectApproxEqAbs(@as(f64, 0.5), parseF64(".5").?, 1e-15);
    try t.expectApproxEqAbs(@as(f64, -0.75), parseF64("-.75").?, 1e-15);
    try t.expectApproxEqAbs(@as(f64, 1.0), parseF64("1.").?, 1e-15);
    try t.expectApproxEqAbs(@as(f64, 7e-6), parseF64("0.000007").?, 1e-20);
    try t.expectApproxEqAbs(@as(f64, 1e10), parseF64("10000000000").?, 1e-5);
    try t.expectApproxEqAbs(@as(f64, -4.2861222e-16), parseF64("-4.2861222e-16").?, 1e-28);
    try t.expectApproxEqAbs(@as(f64, -5e-51), parseF64("-5e-51").?, 1e-62);
    try t.expectApproxEqAbs(@as(f64, 1234567890123456.5), parseF64("1234567890123456.5").?, 1.0);

    // Invalid floats MUST be rejected (never parsed as 0!)
    const bad_floats = [_][]const u8{
        "",      "+",    "-",   ".",    "+.",    "-.",     "1e",  "1E",
        "1e+",   "1e-",  ".5e", "1.e+", "e5",    "E+5",    ".e5", "1.2.3",
        "12abc", "1e2x", "abc", "true", "false", "1.0foo", "inf", "nan",
    };
    for (bad_floats) |bf| {
        try t.expectEqual(@as(?f64, null), parseF64(bf));
    }
}

test "bulk float and int array scanners (stack + heap spill)" {
    const t = std.testing;
    const alloc = t.allocator;

    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();

    // Build a 400-element float array (> 256 stack cap) with comments
    var fsrc: std.ArrayList(u8) = .empty;
    defer fsrc.deinit(alloc);
    try fsrc.appendSlice(alloc, "[ # comment\n");
    for (0..400) |idx| {
        var tmp: [32]u8 = undefined;
        const s = try std.fmt.bufPrint(&tmp, "{d}.5 ", .{idx});
        try fsrc.appendSlice(alloc, s);
    }
    try fsrc.appendSlice(alloc, "]");

    var err: ParseError = .{};
    var lex = try Lexer.initMemory(alloc, fsrc.items, "bulk_f.pbrt", &err);
    defer lex.deinit();
    const lb = lex.next();
    try t.expectEqual(TokenKind.lbrack, lb.kind);
    const farr = lex.scanFloatArray(arena.allocator(), lb.loc, &err) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(usize, 400), farr.len);
    try t.expectApproxEqAbs(@as(Float, 0.5), farr[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 399.5), farr[399], 1e-6);

    // Build a 300-element int array (> 256 stack cap) including INT32_MIN
    var isrc: std.ArrayList(u8) = .empty;
    defer isrc.deinit(alloc);
    try isrc.appendSlice(alloc, "[ -2147483648 2147483647 ");
    for (0..298) |idx| {
        var tmp: [32]u8 = undefined;
        const s = try std.fmt.bufPrint(&tmp, "{d} ", .{idx});
        try isrc.appendSlice(alloc, s);
    }
    try isrc.appendSlice(alloc, "]");

    var lex_i = try Lexer.initMemory(alloc, isrc.items, "bulk_i.pbrt", &err);
    defer lex_i.deinit();
    const lb_i = lex_i.next();
    try t.expectEqual(TokenKind.lbrack, lb_i.kind);
    const iarr = lex_i.scanIntArray(arena.allocator(), lb_i.loc, &err) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(usize, 300), iarr.len);
    try t.expectEqual(std.math.minInt(i32), iarr[0]);
    try t.expectEqual(std.math.maxInt(i32), iarr[1]);
    try t.expectEqual(@as(i32, 297), iarr[299]);
}

test "lookahead preserves escaped strings, source locations and EOF" {
    const t = std.testing;
    var err: ParseError = .{};
    try t.expectError(error.OpenFailed, Lexer.openFile(t.allocator, "", &err));
    try t.expect(err.has_error and err.line == 1 and err.column == 1);
    try t.expectEqualStrings("<null>", err.filename());
    try t.expectEqualStrings("empty filename", err.message());
    err.reset();
    var lex = try Lexer.initMemory(t.allocator, "# ignored\n  \"a\\tb\" [ ]", "look.pbrt", &err);
    defer lex.deinit();
    for (0..2) |_| {
        const tok = lex.peek();
        try t.expect(tok.eql("a\tb"));
        try t.expectEqual(2, tok.loc.line);
        try t.expectEqual(3, tok.loc.column);
    }
    const saved = lex.next();
    try t.expectEqual(TokenKind.string, saved.kind);
    lex.unget(saved);
    try t.expect(lex.next().eql("a\tb"));
    try t.expectEqual(TokenKind.lbrack, lex.next().kind);
    try t.expectEqual(TokenKind.rbrack, lex.next().kind);
    try t.expectEqual(TokenKind.eof, lex.peek().kind);
    try t.expectEqual(TokenKind.eof, lex.next().kind);
}

test "CLI hex floats and range checks are distinct from scene tokens" {
    const t = std.testing;
    try t.expectEqual(@as(Float, -12), parseCliFloat("-0x1.8p+3").?);
    try t.expect(parseFloat("-0x1.8p+3") == null);
    for ([_][]const u8{ "0x", "0x1p", "0x1.2.3", "0x1p9999", "1e9999", "NaN", "123junk" }) |bad|
        try t.expect(parseCliFloat(bad) == null);
}

test "lexer allocation failures retain the token location and release scratch space" {
    const t = std.testing;
    var err = ParseError{};
    var quoted = try Lexer.initMemory(t.failing_allocator, "\n  \"a\\tb\"", "quote.pbrt", &err);
    defer quoted.deinit();
    try t.expectEqual(TokenKind.err, quoted.next().kind);
    try t.expectEqualStrings("out of memory decoding string", quoted.err.message());
    try t.expectEqualStrings("quote.pbrt", quoted.err.filename());
    try t.expect(quoted.err.line == 2 and quoted.err.column == 3);

    // Fail the initial spill from the 256-element stack, a second growth,
    // then the final copy into the caller's arena.
    var source: [4 + 2 * 513 + 1]u8 = undefined;
    @memcpy(source[0..4], "\n  [");
    for (0..513) |i| @memcpy(source[4 + i * 2 ..][0..2], "1 ");
    source[source.len - 1] = ']';
    for ([_]bool{ false, true }) |integers| {
        for (0..3) |step| {
            err.reset();
            var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = step, .resize_fail_index = 0 });
            var lex = try Lexer.initMemory(fail.allocator(), &source, "array.pbrt", &err);
            defer lex.deinit();
            const start = lex.next();
            try t.expectEqual(TokenKind.lbrack, start.kind);
            if (integers) {
                try t.expect(lex.scanIntArray(fail.allocator(), start.loc, &err) == null);
            } else {
                try t.expect(lex.scanFloatArray(fail.allocator(), start.loc, &err) == null);
            }
            try t.expect(fail.has_induced_failure and err.has_error);
            try t.expectEqual(fail.allocated_bytes, fail.freed_bytes);
            try t.expectEqualStrings("array.pbrt", err.filename());
            try t.expectEqual(2, err.line);
            const columns = [_]u32{ 516, 1028, 3 };
            try t.expectEqual(columns[step], err.column);
            try t.expect(std.mem.startsWith(u8, err.message(), if (step == 2) "out of memory allocating" else "out of memory growing"));
            try t.expect(std.mem.indexOf(u8, err.message(), if (integers) "integer array" else "float array") != null);
        }
    }
}
