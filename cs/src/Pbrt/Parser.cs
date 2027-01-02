// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/parser.h and parser.cpp
//
// File tokens are UTF-8 slices valid until the next advance of the
// tokenizer. Columns count bytes, including pbrt's ungetChar adjustment.
// FormattingParserTarget writes to a TextWriter (stdout by default), and its
// destructor's error check happens in EndOfFiles(). Numbers are parsed as
// pbrt does with double-conversion: decimal or hexadecimal integers, and
// decimal floats rounded directly to Float.

using System.Buffers;
using System.Globalization;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Text;

namespace Pbrt;

// ParserTarget Definition
public abstract class ParserTarget
{
    // ParserTarget Interface
    public abstract void Scale(Float sx, Float sy, Float sz, FileLoc loc);
    public abstract void Shape(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Option(string name, string value, FileLoc loc);
    public abstract void Identity(FileLoc loc);
    public abstract void Translate(Float dx, Float dy, Float dz, FileLoc loc);
    public abstract void Rotate(Float angle, Float ax, Float ay, Float az, FileLoc loc);
    public abstract void LookAt(Float ex, Float ey, Float ez, Float lx, Float ly, Float lz, Float ux, Float uy,
                                Float uz, FileLoc loc);
    public abstract void ConcatTransform(Float[] transform, FileLoc loc);
    public abstract void Transform(Float[] transform, FileLoc loc);
    public abstract void CoordinateSystem(string name, FileLoc loc);
    public abstract void CoordSysTransform(string name, FileLoc loc);
    public abstract void ActiveTransformAll(FileLoc loc);
    public abstract void ActiveTransformEndTime(FileLoc loc);
    public abstract void ActiveTransformStartTime(FileLoc loc);
    public abstract void TransformTimes(Float start, Float end, FileLoc loc);

    public abstract void ColorSpace(string n, FileLoc loc);
    public abstract void PixelFilter(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Film(string type, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Accelerator(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Integrator(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Camera(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void MakeNamedMedium(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void MediumInterface(string insideName, string outsideName, FileLoc loc);
    public abstract void Sampler(string name, List<ParsedParameter> parameters, FileLoc loc);

    public abstract void WorldBegin(FileLoc loc);
    public abstract void AttributeBegin(FileLoc loc);
    public abstract void AttributeEnd(FileLoc loc);
    public abstract void Attribute(string target, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void Texture(string name, string type, string texname, List<ParsedParameter> parameters,
                                 FileLoc loc);
    public abstract void Material(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void MakeNamedMaterial(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void NamedMaterial(string name, FileLoc loc);
    public abstract void LightSource(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void AreaLightSource(string name, List<ParsedParameter> parameters, FileLoc loc);
    public abstract void ReverseOrientation(FileLoc loc);
    public abstract void ObjectBegin(string name, FileLoc loc);
    public abstract void ObjectEnd(FileLoc loc);
    public abstract void ObjectInstance(string name, FileLoc loc);

    public abstract void EndOfFiles();

    // ParserTarget Protected Methods
    protected void ErrorExitDeferred(string message)
    {
        errorExit = true;
        Error(message);
    }

    protected void ErrorExitDeferred(FileLoc? loc, string message)
    {
        errorExit = true;
        Error(loc, message);
    }

    protected bool errorExit = false;
}

// Token Definition
public readonly struct Token(string token, FileLoc loc)
{
    public readonly string token = token;
    public readonly FileLoc loc = loc;

    public override string ToString() => $"[ Token token: {token} loc: {loc} ]";
}

// Zero-allocation UTF-8 token slice used internally by parse()/parseParameters().
internal readonly ref struct Utf8Token(ReadOnlySpan<byte> bytes, FileLoc loc)
{
    public readonly ReadOnlySpan<byte> Bytes = bytes;
    public readonly FileLoc Loc = loc;
}

// Tokenizer Definition
public sealed class Tokenizer : IDisposable
{
    private static readonly StatMemoryCounter tokenizerMemory = new("Memory/Tokenizer buffers");

    // Tokenizer Public Members
    // Just for parse().
    // TODO? Have a method to set this?
    public FileLoc loc;

    // Tokenizer Private Members
    // This function is called if there is an error during lexing.
    private readonly Action<string, FileLoc?> errorCallback;
    private byte[] contents;
    private int pos, end;
    private Stream? input;
    private bool pooled;
    private byte[]? escapeBuf;

    // Tokenizer Public Methods
    public Tokenizer(string str, string filename, Action<string, FileLoc?> errorCallback)
        : this(Encoding.UTF8.GetBytes(str), filename, errorCallback, checkUtf16Bom: false)
    {
    }

    private Tokenizer(byte[] bytes, string filename, Action<string, FileLoc?> errorCallback, bool checkUtf16Bom = true)
    {
        this.errorCallback = errorCallback;
        contents = bytes;
        loc = new FileLoc(filename);
        pos = 0;
        end = contents.Length;
        tokenizerMemory.Add(contents.Length);
        if (checkUtf16Bom)
            CheckUTF(bytes);
    }

    public static Tokenizer? CreateFromFile(string filename, Action<string, FileLoc?> errorCallback)
    {
        Tokenizer tokenizer = new([], filename == "-" ? "<stdin>" : filename, errorCallback, false);
        try
        {
            if (filename == "-")
                tokenizer.input = Console.OpenStandardInput();
            else if (HasExtension(filename, ".gz"))
                tokenizer.input = OpenGzip(filename, out _);
            else
                tokenizer.input = File.OpenRead(InputPath(filename));

            tokenizer.contents = ArrayPool<byte>.Shared.Rent(64 * 1024);
            tokenizer.pooled = true;
            tokenizerMemory.Add(tokenizer.contents.Length);
            tokenizer.Refill(0, tokenizer.loc);
            tokenizer.CheckUTF(tokenizer.contents.AsSpan(0, tokenizer.end));
            return tokenizer;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            tokenizer.Dispose();
            errorCallback($"{filename}: {e.Message}", null);
            return null;
        }
        catch
        {
            tokenizer.Dispose();
            throw;
        }
    }

    public void Dispose()
    {
        input?.Dispose();
        input = null;
        tokenizerMemory.Add(-contents.LongLength - (escapeBuf?.LongLength ?? 0));
        if (pooled)
            ArrayPool<byte>.Shared.Return(contents);
        contents = [];
        escapeBuf = null;
        pooled = false;
        pos = end = 0;
    }

    // Retain at most the unfinished token. Re-scanning it from its original
    // location also handles a split escape or UTF-8 code point. Only tokens
    // larger than a chunk cause growth, geometrically, never the whole file.
    private void Refill(int start, FileLoc startLoc)
    {
        int keep = end - start;
        if (keep == contents.Length)
        {
            byte[] larger = ArrayPool<byte>.Shared.Rent(checked(keep * 2));
            contents.CopyTo(larger, 0);
            tokenizerMemory.Add(larger.Length - contents.Length);
            ArrayPool<byte>.Shared.Return(contents);
            contents = larger;
        }
        else if (keep != 0)
            contents.AsSpan(start, keep).CopyTo(contents);

        loc = startLoc;
        pos = 0;
        int space = contents.Length - keep;
        int n = input!.ReadAtLeast(contents.AsSpan(keep), space, throwOnEndOfStream: false);
        end = keep + n;
        if (n < space)
        {
            if (input is System.IO.Compression.GZipStream gzip)
                CheckGzipEnd(gzip);
            input.Dispose();
            input = null;
        }
    }

    public static Tokenizer CreateFromString(string str, Action<string, FileLoc?> errorCallback) =>
        new(str, "<stdin>", errorCallback);

    // Tokenizer Private Methods
    private void CheckUTF(ReadOnlySpan<byte> c)
    {
        // https://en.wikipedia.org/wiki/Byte_order_mark
        if (c.Length >= 2 && ((c[0] == 0xfe && c[1] == 0xff) || (c[0] == 0xff && c[1] == 0xfe)))
            errorCallback("File is encoded with UTF-16, which is not currently " +
                          "supported by pbrt (https://github.com/mmp/pbrt-v4/issues/136).", loc);
    }

    private static byte decodeEscapedByte(byte ch, FileLoc loc)
    {
        switch (ch)
        {
            case (byte)'b':
                return (byte)'\b';
            case (byte)'f':
                return (byte)'\f';
            case (byte)'n':
                return (byte)'\n';
            case (byte)'r':
                return (byte)'\r';
            case (byte)'t':
                return (byte)'\t';
            case (byte)'\\':
                return (byte)'\\';
            case (byte)'\'':
                return (byte)'\'';
            case (byte)'\"':
                return (byte)'\"';
            default:
                ErrorExit(loc, $"unexpected escaped character \"{(char)ch}\"");
                return 0; // NOTREACHED
        }
    }

    internal bool NextUtf8(out Utf8Token token)
    {
        try
        {
            return Scan(out token);
        }
        catch (Exception e) when (e is IOException or InvalidDataException)
        {
            Dispose();
            errorCallback($"{loc.filename}: {e.Message}", loc);
            token = default;
            return false;
        }
    }

    private bool Scan(out Utf8Token token)
    {
    retry:
        byte[] buf = contents;
        ref byte data = ref MemoryMarshal.GetArrayDataReference(buf);
        int p = pos;
        int e = end;
        int line = loc.line;
        int col = loc.column;

        while (true)
        {
            while (p < e)
            {
                byte ws = Unsafe.Add(ref data, p);
                if (ws == (byte)' ' || ws == (byte)'\t' || ws == (byte)'\r')
                {
                    ++p;
                    ++col;
                }
                else if (ws == (byte)'\n')
                {
                    ++p;
                    ++line;
                    col = 0;
                }
                else
                    break;
            }

            if (p == e)
            {
                pos = p;
                loc.line = line;
                loc.column = col;
                if (input != null)
                {
                    Refill(p, loc);
                    goto retry;
                }
                Dispose();
                token = default;
                return false;
            }

            int tokenStart = p;
            FileLoc startLoc = new(loc.filename) { line = line, column = col };

            byte ch = Unsafe.Add(ref data, p++);
            ++col;

            if (ch == (byte)'"')
            {
                // scan to closing quote
                bool haveEscaped = false;
                while (true)
                {
                    if (p == e)
                    {
                        if (input != null)
                        {
                            Refill(tokenStart, startLoc);
                            goto retry;
                        }
                        pos = p;
                        loc.line = line;
                        loc.column = col;
                        errorCallback("premature EOF", startLoc);
                        token = default;
                        return false;
                    }
                    byte c = Unsafe.Add(ref data, p++);
                    if (c == (byte)'"')
                    {
                        ++col;
                        break;
                    }
                    if (c == (byte)'\n')
                    {
                        ++line;
                        col = 0;
                        pos = p;
                        loc.line = line;
                        loc.column = col;
                        errorCallback("unterminated string", startLoc);
                        token = default;
                        return false;
                    }
                    if (c == (byte)'\\')
                    {
                        ++col;
                        haveEscaped = true;
                        // Grab the next byte
                        if (p == e)
                        {
                            if (input != null)
                            {
                                Refill(tokenStart, startLoc);
                                goto retry;
                            }
                            pos = p;
                            loc.line = line;
                            loc.column = col;
                            errorCallback("premature EOF", startLoc);
                            token = default;
                            return false;
                        }
                        byte esc = Unsafe.Add(ref data, p++);
                        if (esc == (byte)'\n')
                        {
                            ++line;
                            col = 0;
                        }
                        else
                            ++col;
                    }
                    else
                    {
                        ++col;
                    }
                }

                pos = p;
                loc.line = line;
                loc.column = col;

                if (!haveEscaped)
                {
                    token = new Utf8Token(buf.AsSpan(tokenStart, p - tokenStart), startLoc);
                    return true;
                }

                int rawLen = p - tokenStart;
                if (escapeBuf == null || escapeBuf.Length < rawLen)
                {
                    byte[] larger = new byte[Math.Max(256, rawLen)];
                    tokenizerMemory.Add(larger.Length - (escapeBuf?.Length ?? 0));
                    escapeBuf = larger;
                }
                int outLen = 0;
                for (int i = tokenStart; i < p; ++i)
                {
                    byte b = Unsafe.Add(ref data, i);
                    if (b != (byte)'\\')
                        escapeBuf[outLen++] = b;
                    else
                    {
                        ++i;
                        CHECK_LT(i, p);
                        escapeBuf[outLen++] = decodeEscapedByte(Unsafe.Add(ref data, i), startLoc);
                    }
                }
                token = new Utf8Token(escapeBuf.AsSpan(0, outLen), startLoc);
                return true;
            }
            else if (ch == (byte)'[' || ch == (byte)']')
            {
                pos = p;
                loc.line = line;
                loc.column = col;
                token = new Utf8Token(buf.AsSpan(tokenStart, 1), startLoc);
                return true;
            }
            else if (ch == (byte)'#')
            {
                // comment: scan to EOL (or EOF)
                while (p < e)
                {
                    byte c = Unsafe.Add(ref data, p);
                    if (c == (byte)'\n' || c == (byte)'\r')
                    {
                        // Match getChar() + ungetChar() column tracking.
                        if (c == (byte)'\n')
                            col = 0;
                        else
                            ++col;
                        break;
                    }
                    ++p;
                    ++col;
                }
                if (p == e && input != null)
                {
                    Refill(tokenStart, startLoc);
                    goto retry;
                }
                pos = p;
                loc.line = line;
                loc.column = col;
                token = new Utf8Token(buf.AsSpan(tokenStart, p - tokenStart), startLoc);
                return true;
            }
            else
            {
                // Regular statement or numeric token; scan until we hit a
                // space, opening quote, or bracket.
                while (p < e)
                {
                    byte c = Unsafe.Add(ref data, p);
                    if (c == (byte)' ' || c == (byte)'\n' || c == (byte)'\t' || c == (byte)'\r' ||
                        c == (byte)'"' || c == (byte)'[' || c == (byte)']')
                    {
                        // Match getChar() + ungetChar() column tracking.
                        if (c == (byte)'\n')
                            col = 0;
                        else
                            ++col;
                        break;
                    }
                    ++p;
                    ++col;
                }
                if (p == e && input != null)
                {
                    Refill(tokenStart, startLoc);
                    goto retry;
                }
                pos = p;
                loc.line = line;
                loc.column = col;
                token = new Utf8Token(buf.AsSpan(tokenStart, p - tokenStart), startLoc);
                return true;
            }
        }
    }

    public Token? Next()
    {
        if (!NextUtf8(out Utf8Token tok))
            return null;
        if (tok.Bytes.Length == 1)
        {
            byte b = tok.Bytes[0];
            if (b == (byte)'[')
                return new Token("[", tok.Loc);
            if (b == (byte)']')
                return new Token("]", tok.Loc);
        }
        return new Token(Encoding.UTF8.GetString(tok.Bytes), tok.Loc);
    }
}

public static partial class Util
{
    private static int parseInt(Utf8Token t)
    {
        ReadOnlySpan<byte> s = t.Bytes;
        bool negate = s[0] == (byte)'-';

        int index = 0;
        if (s[0] == (byte)'+' || s[0] == (byte)'-')
            ++index;
        int len = s.Length;
        if (index == len)
            ErrorExit(t.Loc, $"\"{Encoding.UTF8.GetString(s)}\": expected a number");

        // The magnitude of the most negative int is one more than the maximum.
        long maxMagnitude = (long)int.MaxValue + (negate ? 1 : 0);
        long value = 0;
        ref byte bRef = ref MemoryMarshal.GetReference(s);
        while (index < len)
        {
            byte b = Unsafe.Add(ref bRef, index);
            uint d = (uint)(b - (byte)'0');
            if (d > 9u)
                ErrorExit(t.Loc, $"\"{(char)b}\": expected a number");
            value = 10 * value + d;
            ++index;

            if (value > maxMagnitude)
                ErrorExit(t.Loc, $"{Encoding.UTF8.GetString(s)}: numeric value can't be represented as a 32-bit integer.");
        }

        return (int)(negate ? -value : value);
    }

    // double-conversion's StringToFloat() with ALLOW_HEX and no junk,
    // spaces, infinity or NaN; returns false if _s_ isn't all a number.
    internal static bool StringToFloat(string s, out Float v)
    {
        v = 0;
        int i = 0;
        bool negative = false;
        if (i < s.Length && (s[i] == '+' || s[i] == '-'))
        {
            negative = s[i] == '-';
            ++i;
        }
        if (i + 1 < s.Length && s[i] == '0' && (s[i + 1] == 'x' || s[i + 1] == 'X'))
        {
            // Hexadecimal integer
            int start = i + 2;
            if (start >= s.Length)
                return false;
            for (int j = start; j < s.Length; ++j)
                if (!char.IsAsciiHexDigit(s[j]))
                    return false;
            BigInteger b = BigInteger.Parse("0" + s[start..], NumberStyles.AllowHexSpecifier,
                                            CultureInfo.InvariantCulture);
            v = (Float)b;
            if (negative)
                v = -v;
            return true;
        }

        int mantissaStart = i;
        int nDigits = 0;
        while (i < s.Length && char.IsAsciiDigit(s[i]))
        {
            ++i;
            ++nDigits;
        }
        if (i < s.Length && s[i] == '.')
        {
            ++i;
            while (i < s.Length && char.IsAsciiDigit(s[i]))
            {
                ++i;
                ++nDigits;
            }
        }
        if (nDigits == 0)
            return false;
        if (i < s.Length && (s[i] == 'e' || s[i] == 'E'))
        {
            ++i;
            if (i < s.Length && (s[i] == '+' || s[i] == '-'))
                ++i;
            int expDigits = 0;
            while (i < s.Length && char.IsAsciiDigit(s[i]))
            {
                ++i;
                ++expDigits;
            }
            if (expDigits == 0)
                return false;
        }
        if (i != s.Length)
            return false;
        v = Float.Parse(s.AsSpan(mantissaStart), NumberStyles.Float, CultureInfo.InvariantCulture);
        if (negative)
            v = -v;
        return true;
    }

    internal static bool StringToFloatUtf8(ReadOnlySpan<byte> s, out Float v)
    {
        v = 0;
        int len = s.Length;
        int i = 0;
        bool negative = false;
        if (i < len && (s[i] == (byte)'+' || s[i] == (byte)'-'))
        {
            negative = s[i] == (byte)'-';
            ++i;
        }
        if (i + 1 < len && s[i] == (byte)'0' && (s[i + 1] == (byte)'x' || s[i + 1] == (byte)'X'))
        {
            // Hexadecimal integer fallback
            int start = i + 2;
            if (start >= len)
                return false;
            for (int j = start; j < len; ++j)
                if (!char.IsAsciiHexDigit((char)s[j]))
                    return false;
            BigInteger b = BigInteger.Parse("0" + Encoding.ASCII.GetString(s[start..]),
                                            NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
            v = (Float)b;
            if (negative)
                v = -v;
            return true;
        }

        int mantissaStart = i;
        int nDigits = 0;
        while (i < len && (uint)(s[i] - (byte)'0') <= 9u)
        {
            ++i;
            ++nDigits;
        }
        if (i < len && s[i] == (byte)'.')
        {
            ++i;
            while (i < len && (uint)(s[i] - (byte)'0') <= 9u)
            {
                ++i;
                ++nDigits;
            }
        }
        if (nDigits == 0)
            return false;
        if (i < len && (s[i] == (byte)'e' || s[i] == (byte)'E'))
        {
            ++i;
            if (i < len && (s[i] == (byte)'+' || s[i] == (byte)'-'))
                ++i;
            int expDigits = 0;
            while (i < len && (uint)(s[i] - (byte)'0') <= 9u)
            {
                ++i;
                ++expDigits;
            }
            if (expDigits == 0)
                return false;
        }
        if (i != len)
            return false;
        v = Float.Parse(s[mantissaStart..], NumberStyles.Float, CultureInfo.InvariantCulture);
        if (negative)
            v = -v;
        return true;
    }

    private static readonly StatRareCheck rareLongToken = new(1e-5, "t.token.Length + 1 >= 64");

    private static double parseFloat(Utf8Token t)
    {
        ReadOnlySpan<byte> s = t.Bytes;
        int len = s.Length;
        // Fast path for a single digit
        if (len == 1)
        {
            uint d = (uint)(s[0] - (byte)'0');
            if (d > 9u)
                ErrorExit(t.Loc, $"\"{(char)s[0]}\": expected a number");
            return d;
        }
        // (pbrt copies the token to a 64-character buffer here.)
        CHECK_RARE(rareLongToken, len + 1 >= 64);

        // Fast path for unsigned ASCII integers (matches pbrt's isInteger/strtol fast path).
        ref byte bRef = ref MemoryMarshal.GetReference(s);
        if ((uint)(bRef - (byte)'0') <= 9u)
        {
            if (len <= 18)
            {
                long acc = bRef - (byte)'0';
                bool allDigits = true;
                for (int i = 1; i < len; ++i)
                {
                    uint d = (uint)(Unsafe.Add(ref bRef, i) - (byte)'0');
                    if (d > 9u)
                    {
                        allDigits = false;
                        break;
                    }
                    acc = acc * 10 + d;
                }
                if (allDigits)
                    return acc;
            }
            else
            {
                long acc = bRef - (byte)'0';
                bool allDigits = true, overflow = false;
                for (int i = 1; i < len; ++i)
                {
                    uint d = (uint)(Unsafe.Add(ref bRef, i) - (byte)'0');
                    if (d > 9u)
                    {
                        allDigits = false;
                        break;
                    }
                    if (!overflow)
                    {
                        if (acc > (long.MaxValue - d) / 10)
                            overflow = true;
                        else
                            acc = acc * 10 + d;
                    }
                }
                if (allDigits)
                    return overflow ? long.MaxValue : acc;
            }
        }

        if (!StringToFloatUtf8(s, out Float f))
            ErrorExit(t.Loc, $"{Encoding.UTF8.GetString(s)}: expected a number");

        return f;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool isQuotedString(ReadOnlySpan<byte> s) =>
        s.Length >= 2 && s[0] == (byte)'"' && s[^1] == (byte)'"';

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static ReadOnlySpan<byte> dequoteSpan(Utf8Token t)
    {
        if (!isQuotedString(t.Bytes))
            ErrorExit(t.Loc, $"\"{Encoding.UTF8.GetString(t.Bytes)}\": expected quoted string");
        return t.Bytes[1..^1];
    }

    private static string dequoteString(Utf8Token t)
    {
        ReadOnlySpan<byte> inner = dequoteSpan(t);
        return inner.IsEmpty ? "" : Encoding.UTF8.GetString(inner);
    }

    private static string InternParamType(ReadOnlySpan<byte> s)
    {
        switch (s.Length)
        {
            case 3:
                if (s.SequenceEqual("rgb"u8)) return "rgb";
                break;
            case 4:
                if (s.SequenceEqual("bool"u8)) return "bool";
                break;
            case 5:
                if (s.SequenceEqual("float"u8)) return "float";
                if (s.SequenceEqual("point"u8)) return "point";
                if (s.SequenceEqual("color"u8)) return "color";
                break;
            case 6:
                if (s.SequenceEqual("point3"u8)) return "point3";
                if (s.SequenceEqual("point2"u8)) return "point2";
                if (s.SequenceEqual("string"u8)) return "string";
                if (s.SequenceEqual("normal"u8)) return "normal";
                if (s.SequenceEqual("vector"u8)) return "vector";
                break;
            case 7:
                if (s.SequenceEqual("integer"u8)) return "integer";
                if (s.SequenceEqual("vector3"u8)) return "vector3";
                if (s.SequenceEqual("vector2"u8)) return "vector2";
                if (s.SequenceEqual("texture"u8)) return "texture";
                break;
            case 8:
                if (s.SequenceEqual("spectrum"u8)) return "spectrum";
                break;
            case 9:
                if (s.SequenceEqual("blackbody"u8)) return "blackbody";
                break;
        }
        return Encoding.UTF8.GetString(s);
    }

    private static string InternParamName(ReadOnlySpan<byte> s)
    {
        switch (s.Length)
        {
            case 1:
                switch (s[0])
                {
                    case (byte)'P': return "P";
                    case (byte)'N': return "N";
                    case (byte)'S': return "S";
                    case (byte)'L': return "L";
                    case (byte)'I': return "I";
                    case (byte)'k': return "k";
                    case (byte)'u': return "u";
                    case (byte)'v': return "v";
                    case (byte)'g': return "g";
                }
                break;
            case 2:
                if (s.SequenceEqual("uv"u8)) return "uv";
                if (s.SequenceEqual("st"u8)) return "st";
                if (s.SequenceEqual("Kd"u8)) return "Kd";
                if (s.SequenceEqual("Ks"u8)) return "Ks";
                if (s.SequenceEqual("Kr"u8)) return "Kr";
                if (s.SequenceEqual("Kt"u8)) return "Kt";
                break;
            case 3:
                if (s.SequenceEqual("eta"u8)) return "eta";
                if (s.SequenceEqual("fov"u8)) return "fov";
                if (s.SequenceEqual("tex"u8)) return "tex";
                if (s.SequenceEqual("rgb"u8)) return "rgb";
                if (s.SequenceEqual("phi"u8)) return "phi";
                break;
            case 4:
                if (s.SequenceEqual("type"u8)) return "type";
                if (s.SequenceEqual("tex1"u8)) return "tex1";
                if (s.SequenceEqual("tex2"u8)) return "tex2";
                if (s.SequenceEqual("wrap"u8)) return "wrap";
                if (s.SequenceEqual("zmin"u8)) return "zmin";
                if (s.SequenceEqual("zmax"u8)) return "zmax";
                if (s.SequenceEqual("from"u8)) return "from";
                if (s.SequenceEqual("tint"u8)) return "tint";
                break;
            case 5:
                if (s.SequenceEqual("alpha"u8)) return "alpha";
                if (s.SequenceEqual("scale"u8)) return "scale";
                if (s.SequenceEqual("width"u8)) return "width";
                if (s.SequenceEqual("power"u8)) return "power";
                if (s.SequenceEqual("sigma"u8)) return "sigma";
                if (s.SequenceEqual("basis"u8)) return "basis";
                if (s.SequenceEqual("split"u8)) return "split";
                break;
            case 6:
                if (s.SequenceEqual("radius"u8)) return "radius";
                if (s.SequenceEqual("width0"u8)) return "width0";
                if (s.SequenceEqual("width1"u8)) return "width1";
                if (s.SequenceEqual("amount"u8)) return "amount";
                if (s.SequenceEqual("uscale"u8)) return "uscale";
                if (s.SequenceEqual("vscale"u8)) return "vscale";
                if (s.SequenceEqual("udelta"u8)) return "udelta";
                if (s.SequenceEqual("vdelta"u8)) return "vdelta";
                if (s.SequenceEqual("degree"u8)) return "degree";
                if (s.SequenceEqual("filter"u8)) return "filter";
                if (s.SequenceEqual("invert"u8)) return "invert";
                if (s.SequenceEqual("height"u8)) return "height";
                if (s.SequenceEqual("levels"u8)) return "levels";
                if (s.SequenceEqual("phimax"u8)) return "phimax";
                if (s.SequenceEqual("weight"u8)) return "weight";
                break;
            case 7:
                if (s.SequenceEqual("indices"u8)) return "indices";
                if (s.SequenceEqual("mapping"u8)) return "mapping";
                if (s.SequenceEqual("samples"u8)) return "samples";
                if (s.SequenceEqual("xradius"u8)) return "xradius";
                if (s.SequenceEqual("yradius"u8)) return "yradius";
                if (s.SequenceEqual("density"u8)) return "density";
                if (s.SequenceEqual("nlevels"u8)) return "nlevels";
                break;
            case 8:
                if (s.SequenceEqual("filename"u8)) return "filename";
                if (s.SequenceEqual("encoding"u8)) return "encoding";
                if (s.SequenceEqual("maxdepth"u8)) return "maxdepth";
                if (s.SequenceEqual("emission"u8)) return "emission";
                if (s.SequenceEqual("material"u8)) return "material";
                if (s.SequenceEqual("nsamples"u8)) return "nsamples";
                break;
            case 9:
                if (s.SequenceEqual("roughness"u8)) return "roughness";
                if (s.SequenceEqual("normalmap"u8)) return "normalmap";
                if (s.SequenceEqual("materials"u8)) return "materials";
                break;
            case 10:
                if (s.SequenceEqual("uroughness"u8)) return "uroughness";
                if (s.SequenceEqual("vroughness"u8)) return "vroughness";
                if (s.SequenceEqual("edgelength"u8)) return "edgelength";
                break;
            case 11:
                if (s.SequenceEqual("reflectance"u8)) return "reflectance";
                if (s.SequenceEqual("faceIndices"u8)) return "faceIndices";
                if (s.SequenceEqual("pixelbounds"u8)) return "pixelbounds";
                if (s.SequenceEqual("xresolution"u8)) return "xresolution";
                if (s.SequenceEqual("yresolution"u8)) return "yresolution";
                break;
            case 12:
                if (s.SequenceEqual("displacement"u8)) return "displacement";
                break;
            case 13:
                if (s.SequenceEqual("transmittance"u8)) return "transmittance";
                if (s.SequenceEqual("maxanisotropy"u8)) return "maxanisotropy";
                break;
            case 14:
                if (s.SequenceEqual("remaproughness"u8)) return "remaproughness";
                break;
        }
        return Encoding.UTF8.GetString(s);
    }

    private static string InternCommonEntityName(ReadOnlySpan<byte> s)
    {
        switch (s.Length)
        {
            case 0: return "";
            case 3:
                if (s.SequenceEqual("mix"u8)) return "mix";
                if (s.SequenceEqual("bvh"u8)) return "bvh";
                if (s.SequenceEqual("rgb"u8)) return "rgb";
                break;
            case 4:
                if (s.SequenceEqual("disk"u8)) return "disk";
                if (s.SequenceEqual("srgb"u8)) return "srgb";
                if (s.SequenceEqual("sRGB"u8)) return "sRGB";
                if (s.SequenceEqual("path"u8)) return "path";
                break;
            case 5:
                if (s.SequenceEqual("curve"u8)) return "curve";
                if (s.SequenceEqual("shape"u8)) return "shape";
                if (s.SequenceEqual("light"u8)) return "light";
                if (s.SequenceEqual("scale"u8)) return "scale";
                if (s.SequenceEqual("float"u8)) return "float";
                break;
            case 6:
                if (s.SequenceEqual("sphere"u8)) return "sphere";
                if (s.SequenceEqual("medium"u8)) return "medium";
                if (s.SequenceEqual("zsobol"u8)) return "zsobol";
                break;
            case 7:
                if (s.SequenceEqual("plymesh"u8)) return "plymesh";
                if (s.SequenceEqual("diffuse"u8)) return "diffuse";
                if (s.SequenceEqual("texture"u8)) return "texture";
                if (s.SequenceEqual("volpath"u8)) return "volpath";
                break;
            case 8:
                if (s.SequenceEqual("material"u8)) return "material";
                if (s.SequenceEqual("imagemap"u8)) return "imagemap";
                if (s.SequenceEqual("constant"u8)) return "constant";
                if (s.SequenceEqual("cylinder"u8)) return "cylinder";
                if (s.SequenceEqual("spectrum"u8)) return "spectrum";
                if (s.SequenceEqual("gaussian"u8)) return "gaussian";
                if (s.SequenceEqual("infinite"u8)) return "infinite";
                if (s.SequenceEqual("measured"u8)) return "measured";
                break;
            case 9:
                if (s.SequenceEqual("conductor"u8)) return "conductor";
                if (s.SequenceEqual("interface"u8)) return "interface";
                break;
            case 10:
                if (s.SequenceEqual("dielectric"u8)) return "dielectric";
                if (s.SequenceEqual("loopsubdiv"u8)) return "loopsubdiv";
                break;
            case 11:
                if (s.SequenceEqual("perspective"u8)) return "perspective";
                break;
            case 12:
                if (s.SequenceEqual("trianglemesh"u8)) return "trianglemesh";
                if (s.SequenceEqual("bilinearmesh"u8)) return "bilinearmesh";
                break;
            case 13:
                if (s.SequenceEqual("coateddiffuse"u8)) return "coateddiffuse";
                break;
            case 15:
                if (s.SequenceEqual("coatedconductor"u8)) return "coatedconductor";
                break;
        }
        return Encoding.UTF8.GetString(s);
    }

    private const int TokenOptional = 0;
    private const int TokenRequired = 1;

    private enum ValType { Unknown, String, Bool, Float, Int }

    private static int warnedTransformBeginEndDeprecated = 0;

    private static void ParseError(string msg, FileLoc? loc) => ErrorExit(loc, msg);

    private static AsyncJob<int> StartAsyncImport(string fn, BasicSceneBuilder importBuilder) =>
        RunAsync(() =>
        {
            Timer timer = new();
            Tokenizer? timport = Tokenizer.CreateFromFile(fn, ParseError);
            if (timport != null)
                parse(importBuilder, timport);
            LOG_VERBOSE($"Elapsed time to parse \"{fn}\": {timer.ElapsedSeconds():F2}s");
            return 0;
        });

    private ref struct Utf8Parser
    {
        private readonly ParserTarget target;
        private readonly FormattingParserTarget? formattingTarget;
        private readonly bool formatting;
        private readonly List<Tokenizer> fileStack;
        private readonly List<(AsyncJob<int> job, BasicSceneBuilder builder)> imports;
        private bool hasUnget;
        private Utf8Token ungetToken;
        private Float[]? mat16;

        public Utf8Parser(ParserTarget target, Tokenizer initial)
        {
            this.target = target;
            formattingTarget = target as FormattingParserTarget;
            formatting = formattingTarget != null;
            fileStack = [initial];
            imports = [];
            hasUnget = false;
            ungetToken = default;
            mat16 = null;
        }

        private bool NextToken(int flags, out Utf8Token tok)
        {
            if (hasUnget)
            {
                tok = ungetToken;
                hasUnget = false;
                ungetToken = default;
                return true;
            }

            while (true)
            {
                if (fileStack.Count == 0)
                {
                    if ((flags & TokenRequired) != 0)
                        ErrorExit("premature end of file");
                    tok = default;
                    return false;
                }

                if (!fileStack[^1].NextUtf8(out tok))
                {
                    // We've reached EOF in the current file. Anything more to parse?
                    LOG_VERBOSE($"Finished parsing {fileStack[^1].loc.filename}");
                    fileStack.RemoveAt(fileStack.Count - 1);
                }
                else if (tok.Bytes[0] == (byte)'#')
                {
                    // Swallow comments, unless --format or --toply was given, in
                    // which case they're printed to stdout.
                    if (formatting)
                        formattingTarget!.output.Write($"{formattingTarget.indent()}{Encoding.UTF8.GetString(tok.Bytes)}\n");
                }
                else
                    // Regular token; success.
                    return true;
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private void NextTokenRequired(out Utf8Token tok) => NextToken(TokenRequired, out tok);

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private bool NextTokenIsByte(byte b)
        {
            NextTokenRequired(out Utf8Token tok);
            return tok.Bytes.Length == 1 && tok.Bytes[0] == b;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private void Unget(Utf8Token t)
        {
            CHECK(!hasUnget);
            hasUnget = true;
            ungetToken = t;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private string ReadDequotedString()
        {
            NextTokenRequired(out Utf8Token t);
            return dequoteString(t);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private string ReadDequotedInterned()
        {
            NextTokenRequired(out Utf8Token t);
            return InternCommonEntityName(dequoteSpan(t));
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private Float ReadFloat()
        {
            NextTokenRequired(out Utf8Token t);
            return (Float)parseFloat(t);
        }

        private Float[] ReadMat16()
        {
            Float[] m = mat16 ??= new Float[16];
            for (int i = 0; i < 16; ++i)
                m[i] = ReadFloat();
            return m;
        }

        private static void ParamError(Utf8Token t, string msg) =>
            ParseError($"{Encoding.UTF8.GetString(t.Bytes)}: {msg}", t.Loc);

        private static void SyntaxError(Utf8Token t) =>
            ErrorExit(t.Loc, $"Unknown directive: {Encoding.UTF8.GetString(t.Bytes)}");

        private static void AddParamValue(ParsedParameter param, ref ValType valType, Utf8Token t)
        {
            ReadOnlySpan<byte> b = t.Bytes;
            if (isQuotedString(b))
            {
                switch (valType)
                {
                    case ValType.Unknown:
                        valType = ValType.String;
                        break;
                    case ValType.String:
                        break;
                    case ValType.Float:
                        ParamError(t, "expected floating-point value");
                        return;
                    case ValType.Int:
                        ParamError(t, "expected integer value");
                        return;
                    case ValType.Bool:
                        ParamError(t, "expected Boolean value");
                        return;
                }

                param.AddString(dequoteString(t));
            }
            else if (b.Length == 4 && b[0] == (byte)'t' && b.SequenceEqual("true"u8))
            {
                switch (valType)
                {
                    case ValType.Unknown:
                        valType = ValType.Bool;
                        break;
                    case ValType.String:
                        ParamError(t, "expected string value");
                        return;
                    case ValType.Float:
                        ParamError(t, "expected floating-point value");
                        return;
                    case ValType.Int:
                        ParamError(t, "expected integer value");
                        return;
                    case ValType.Bool:
                        break;
                }

                param.AddBool(true);
            }
            else if (b.Length == 5 && b[0] == (byte)'f' && b.SequenceEqual("false"u8))
            {
                switch (valType)
                {
                    case ValType.Unknown:
                        valType = ValType.Bool;
                        break;
                    case ValType.String:
                        ParamError(t, "expected string value");
                        return;
                    case ValType.Float:
                        ParamError(t, "expected floating-point value");
                        return;
                    case ValType.Int:
                        ParamError(t, "expected integer value");
                        return;
                    case ValType.Bool:
                        break;
                }

                param.AddBool(false);
            }
            else
            {
                switch (valType)
                {
                    case ValType.Unknown:
                        valType = ValType.Float;
                        break;
                    case ValType.String:
                        ParamError(t, "expected string value");
                        return;
                    case ValType.Float:
                        break;
                    case ValType.Int:
                        break;
                    case ValType.Bool:
                        ParamError(t, "expected Boolean value");
                        return;
                }

                if (valType == ValType.Int)
                    param.AddInt(parseInt(t));
                else
                    param.AddFloat((Float)parseFloat(t));
            }
        }

#if !PBRT_FLOAT_AS_DOUBLE
        // Common single cubic, in any parameter order. Keep the declarations
        // so an extra field, duplicate, wrong arity or type can resume normal
        // parsing without seeking a compressed stream or losing diagnostics.
        private struct CurveField
        {
            public FileLoc Loc;
            public string Name;
            public int Offset, Count;
            public string? Text;

            public readonly ParsedParameter Expand(ReadOnlySpan<float> data)
            {
                ParsedParameter p = new(Loc)
                {
                    name = Name, type = Name switch { "type" => "string", "P" => "point3", _ => "float" }
                };
                if (Text != null)
                    p.AddString(Text);
                else
                    for (int i = 0; i < Count; ++i)
                        p.AddFloat(data[Offset + i]);
                return p;
            }
        }

        private CurveField[]? curveFields;

        private void ParseCurve(BasicSceneBuilder builder, FileLoc loc)
        {
            CurveField[] fields = curveFields ??= new CurveField[5];
            Span<float> data = stackalloc float[15]; // P[12], width, width0, width1
            data[12] = 1;
            int n = 0, mask = 0;
            string type = "flat";
            ParsedParameter? overflow = null;
            while (NextToken(TokenOptional, out Utf8Token t))
            {
                if (!isQuotedString(t.Bytes))
                {
                    Unget(t);
                    break;
                }
                ReadOnlySpan<byte> decl = dequoteSpan(t);
                int offset = decl.SequenceEqual("point3 P"u8) ? 0 :
                             decl.SequenceEqual("float width"u8) ? 12 :
                             decl.SequenceEqual("float width0"u8) ? 13 :
                             decl.SequenceEqual("float width1"u8) ? 14 :
                             decl.SequenceEqual("string type"u8) ? 15 : -1;
                if (offset < 0 || (mask & (1 << offset)) != 0)
                {
                    Unget(t);
                    goto fallback;
                }
                mask |= 1 << offset;
                ref CurveField field = ref fields[n++];
                field = new CurveField
                {
                    Loc = t.Loc, Offset = offset,
                    Name = offset switch { 0 => "P", 12 => "width", 13 => "width0", 14 => "width1", _ => "type" }
                };
                NextTokenRequired(out Utf8Token value);
                bool bracket = value.Bytes.SequenceEqual("["u8);
                int count = offset == 0 ? 12 : 1;
                ValType kind = ValType.Unknown;
                do
                {
                    if (bracket)
                    {
                        NextTokenRequired(out value);
                        if (value.Bytes.SequenceEqual("]"u8))
                            break;
                    }
                    if (overflow == null && field.Count < count)
                    {
                        if (offset == 15 && isQuotedString(value.Bytes))
                        {
                            var text = dequoteSpan(value);
                            type = text.SequenceEqual("flat"u8) ? "flat" :
                                   text.SequenceEqual("cylinder"u8) ? "cylinder" : dequoteString(value);
                            field.Text = type;
                            field.Count++;
                            kind = ValType.String;
                            continue;
                        }
                        if (offset < 15 && !isQuotedString(value.Bytes) &&
                            !value.Bytes.SequenceEqual("true"u8) && !value.Bytes.SequenceEqual("false"u8))
                        {
                            data[offset + field.Count++] = (Float)parseFloat(value);
                            kind = ValType.Float;
                            continue;
                        }
                    }
                    overflow ??= field.Expand(data);
                    AddParamValue(overflow, ref kind, value);
                } while (bracket);
                if (overflow != null || field.Count != count)
                    goto fallback;
            }

            if ((mask & 1) != 0 && type is "flat" or "cylinder" &&
                builder.TryAppendCurve(data[..12],
                    (mask & (1 << 13)) == 0 ? data[12] : data[13],
                    (mask & (1 << 14)) == 0 ? data[12] : data[14],
                    type == "flat" ? CurveType.Flat : CurveType.Cylinder, loc))
                return;

        fallback:
            List<ParsedParameter> prefix = new(n);
            for (int i = 0; i < n; ++i)
                prefix.Add(i == n - 1 && overflow != null ? overflow : fields[i].Expand(data));
            builder.Shape("curve", ParseParameters(prefix), loc);
        }
#endif

        private List<ParsedParameter> ParseParameters(List<ParsedParameter>? prefix = null)
        {
            List<ParsedParameter> parameterVector = prefix ?? [];

            while (true)
            {
                if (!NextToken(TokenOptional, out Utf8Token t))
                    return parameterVector;

                if (!isQuotedString(t.Bytes))
                {
                    Unget(t);
                    return parameterVector;
                }

                ParsedParameter param = new(t.Loc);
                ReadOnlySpan<byte> decl = dequoteSpan(t);
                int declLen = decl.Length;

                int typeBegin = 0;
                while (typeBegin < declLen && (decl[typeBegin] == (byte)' ' || decl[typeBegin] == (byte)'\t'))
                    ++typeBegin;
                if (typeBegin == declLen)
                    ErrorExit(t.Loc, $"Parameter \"{Encoding.UTF8.GetString(decl)}\" doesn't have a type declaration?!");

                // Find end of type declaration
                int typeEnd = typeBegin;
                while (typeEnd < declLen && decl[typeEnd] != (byte)' ' && decl[typeEnd] != (byte)'\t')
                    ++typeEnd;
                param.type = InternParamType(decl[typeBegin..typeEnd]);

                if (formatting)
                { // close enough: upgrade...
                    if (param.type == "point")
                        param.type = "point3";
                    else if (param.type == "vector")
                        param.type = "vector3";
                    else if (param.type == "color")
                        param.type = "rgb";
                }

                int nameBegin = typeEnd;
                while (nameBegin < declLen && (decl[nameBegin] == (byte)' ' || decl[nameBegin] == (byte)'\t'))
                    ++nameBegin;
                if (nameBegin == declLen)
                    ErrorExit(t.Loc, $"Unable to find parameter name from \"{Encoding.UTF8.GetString(decl)}\"");

                int nameEnd = nameBegin;
                while (nameEnd < declLen && decl[nameEnd] != (byte)' ' && decl[nameEnd] != (byte)'\t')
                    ++nameEnd;
                param.name = InternParamName(decl[nameBegin..nameEnd]);

                ValType valType = param.type == "integer" ? ValType.Int : ValType.Unknown;

                NextTokenRequired(out Utf8Token val);

                if (val.Bytes.Length == 1 && val.Bytes[0] == (byte)'[')
                {
                    while (true)
                    {
                        NextTokenRequired(out val);
                        if (val.Bytes.Length == 1 && val.Bytes[0] == (byte)']')
                            break;
                        AddParamValue(param, ref valType, val);
                    }
                }
                else
                    AddParamValue(param, ref valType, val);

                if (formatting && param.type == "bool" && param.StringCount > 0)
                {
                    List<string> strs = param.StringsReadOnly;
                    param.ClearStrings();
                    foreach (string b in strs)
                    {
                        if (b == "true")
                            param.AddBool(true);
                        else if (b == "false")
                            param.AddBool(false);
                        else
                            Error(param.loc, $"{b}: neither \"true\" nor \"false\" in bool " + "parameter list.");
                    }
                }

                parameterVector.Add(param);
            }
        }

        public void Run()
        {
            try { ParseStatements(); }
            finally
            {
                foreach (Tokenizer file in fileStack)
                    file.Dispose();
            }
        }

        private void ParseStatements()
        {
            while (NextToken(TokenOptional, out Utf8Token tok))
            {
                ReadOnlySpan<byte> s = tok.Bytes;
                FileLoc tokLoc = tok.Loc;

                switch (s[0])
                {
                    case (byte)'A':
                        if (s.SequenceEqual("AttributeBegin"u8))
                            target.AttributeBegin(tokLoc);
                        else if (s.SequenceEqual("AttributeEnd"u8))
                            target.AttributeEnd(tokLoc);
                        else if (s.SequenceEqual("Attribute"u8))
                            target.Attribute(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("ActiveTransform"u8))
                        {
                            NextTokenRequired(out Utf8Token a);
                            if (a.Bytes.SequenceEqual("All"u8))
                                target.ActiveTransformAll(tokLoc);
                            else if (a.Bytes.SequenceEqual("EndTime"u8))
                                target.ActiveTransformEndTime(tokLoc);
                            else if (a.Bytes.SequenceEqual("StartTime"u8))
                                target.ActiveTransformStartTime(tokLoc);
                            else
                                ErrorExit(tokLoc, "Unknown directive: ActiveTransform");
                        }
                        else if (s.SequenceEqual("AreaLightSource"u8))
                            target.AreaLightSource(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("Accelerator"u8))
                            target.Accelerator(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'C':
                        if (s.SequenceEqual("ConcatTransform"u8))
                        {
                            if (!NextTokenIsByte((byte)'['))
                                ErrorExit(tokLoc, "Unknown directive: ConcatTransform");
                            Float[] m = ReadMat16();
                            if (!NextTokenIsByte((byte)']'))
                                ErrorExit(tokLoc, "Unknown directive: ConcatTransform");
                            target.ConcatTransform(m, tokLoc);
                        }
                        else if (s.SequenceEqual("CoordinateSystem"u8))
                            target.CoordinateSystem(ReadDequotedString(), tokLoc);
                        else if (s.SequenceEqual("CoordSysTransform"u8))
                            target.CoordSysTransform(ReadDequotedString(), tokLoc);
                        else if (s.SequenceEqual("ColorSpace"u8))
                            target.ColorSpace(ReadDequotedInterned(), tokLoc);
                        else if (s.SequenceEqual("Camera"u8))
                            target.Camera(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'F':
                        if (s.SequenceEqual("Film"u8))
                            target.Film(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'I':
                        if (s.SequenceEqual("Integrator"u8))
                            target.Integrator(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("Include"u8))
                        {
                            string filename = ReadDequotedString();
                            if (formatting)
                                formattingTarget!.output.Write($"{formattingTarget.indent()}Include \"{filename}\"\n");
                            else
                            {
                                filename = ResolveFilename(filename);
                                // Catch Include cycles, which would otherwise recurse
                                // until memory is exhausted.
                                string? fullFilename = FullInputPath(filename);
                                foreach (Tokenizer f in fileStack)
                                {
                                    if (f.loc.filename == filename ||
                                        (fullFilename != null && f.loc.filename != "<stdin>" &&
                                         FullInputPath(f.loc.filename) == fullFilename))
                                        ErrorExit(tokLoc, $"{filename}: recursive Include of file");
                                }
                                Tokenizer? tinc = Tokenizer.CreateFromFile(filename, ParseError);
                                if (tinc != null)
                                {
                                    LOG_VERBOSE($"Started parsing {tinc.loc.filename}");
                                    fileStack.Add(tinc);
                                }
                            }
                        }
                        else if (s.SequenceEqual("Import"u8))
                        {
                            string filename = ReadDequotedString();
                            if (formatting)
                                formattingTarget!.output.Write($"{formattingTarget.indent()}Import \"{filename}\"\n");
                            else
                            {
                                BasicSceneBuilder? builder = target as BasicSceneBuilder;
                                CHECK(builder != null);

                                if (builder!.currentBlock != BasicSceneBuilder.BlockState.WorldBlock)
                                    ErrorExit(tokLoc, "Import statement only allowed inside world " +
                                                      "definition block.");

                                filename = ResolveFilename(filename);
                                BasicSceneBuilder importBuilder = builder.CopyForImport();

                                if (RunningThreads() == 1)
                                {
                                    Tokenizer? timport = Tokenizer.CreateFromFile(filename, ParseError);
                                    if (timport != null)
                                        parse(importBuilder, timport);
                                    builder.MergeImported(importBuilder);
                                }
                                else
                                    imports.Add((StartAsyncImport(filename, importBuilder), importBuilder));
                            }
                        }
                        else if (s.SequenceEqual("Identity"u8))
                            target.Identity(tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'L':
                        if (s.SequenceEqual("LightSource"u8))
                            target.LightSource(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("LookAt"u8))
                        {
                            Float ex = ReadFloat(), ey = ReadFloat(), ez = ReadFloat();
                            Float lx = ReadFloat(), ly = ReadFloat(), lz = ReadFloat();
                            Float ux = ReadFloat(), uy = ReadFloat(), uz = ReadFloat();
                            target.LookAt(ex, ey, ez, lx, ly, lz, ux, uy, uz, tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'M':
                        if (s.SequenceEqual("MakeNamedMaterial"u8))
                            target.MakeNamedMaterial(ReadDequotedString(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("MakeNamedMedium"u8))
                            target.MakeNamedMedium(ReadDequotedString(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("Material"u8))
                            target.Material(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("MediumInterface"u8))
                        {
                            string name0 = ReadDequotedString(), name1;

                            // Check for optional second parameter
                            if (NextToken(TokenOptional, out Utf8Token second))
                            {
                                if (isQuotedString(second.Bytes))
                                    name1 = dequoteString(second);
                                else
                                {
                                    Unget(second);
                                    name1 = name0;
                                }
                            }
                            else
                                name1 = name0;

                            target.MediumInterface(name0, name1, tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'N':
                        if (s.SequenceEqual("NamedMaterial"u8))
                            target.NamedMaterial(ReadDequotedString(), tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'O':
                        if (s.SequenceEqual("ObjectBegin"u8))
                            target.ObjectBegin(ReadDequotedString(), tokLoc);
                        else if (s.SequenceEqual("ObjectEnd"u8))
                            target.ObjectEnd(tokLoc);
                        else if (s.SequenceEqual("ObjectInstance"u8))
                            target.ObjectInstance(ReadDequotedString(), tokLoc);
                        else if (s.SequenceEqual("Option"u8))
                        {
                            string name = ReadDequotedString();
                            NextTokenRequired(out Utf8Token valTok);
                            string value = Encoding.UTF8.GetString(valTok.Bytes);
                            target.Option(name, value, tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'P':
                        if (s.SequenceEqual("PixelFilter"u8))
                            target.PixelFilter(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'R':
                        if (s.SequenceEqual("ReverseOrientation"u8))
                            target.ReverseOrientation(tokLoc);
                        else if (s.SequenceEqual("Rotate"u8))
                        {
                            Float angle = ReadFloat(), ax = ReadFloat(), ay = ReadFloat(), az = ReadFloat();
                            target.Rotate(angle, ax, ay, az, tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'S':
                        if (s.SequenceEqual("Shape"u8))
                        {
                            string name = ReadDequotedInterned();
#if !PBRT_FLOAT_AS_DOUBLE
                            if (name == "curve" && target is BasicSceneBuilder builder && builder.CanBatchCurves)
                                ParseCurve(builder, tokLoc);
                            else
#endif
                                target.Shape(name, ParseParameters(), tokLoc);
                        }
                        else if (s.SequenceEqual("Sampler"u8))
                            target.Sampler(ReadDequotedInterned(), ParseParameters(), tokLoc);
                        else if (s.SequenceEqual("Scale"u8))
                        {
                            Float sx = ReadFloat(), sy = ReadFloat(), sz = ReadFloat();
                            target.Scale(sx, sy, sz, tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'T':
                        if (s.SequenceEqual("TransformBegin"u8))
                        {
                            if (formattingTarget != null)
                                formattingTarget.TransformBegin(tokLoc);
                            else
                            {
                                if (Interlocked.Exchange(ref warnedTransformBeginEndDeprecated, 1) == 0)
                                    Warning(tokLoc, "TransformBegin/End are deprecated and should " +
                                                    "be replaced with AttributeBegin/End");
                                target.AttributeBegin(tokLoc);
                            }
                        }
                        else if (s.SequenceEqual("TransformEnd"u8))
                        {
                            if (formattingTarget != null)
                                formattingTarget.TransformEnd(tokLoc);
                            else
                                target.AttributeEnd(tokLoc);
                        }
                        else if (s.SequenceEqual("Transform"u8))
                        {
                            if (!NextTokenIsByte((byte)'['))
                                ErrorExit(tokLoc, "Unknown directive: Transform");
                            Float[] m = ReadMat16();
                            if (!NextTokenIsByte((byte)']'))
                                ErrorExit(tokLoc, "Unknown directive: Transform");
                            target.Transform(m, tokLoc);
                        }
                        else if (s.SequenceEqual("Translate"u8))
                        {
                            Float dx = ReadFloat(), dy = ReadFloat(), dz = ReadFloat();
                            target.Translate(dx, dy, dz, tokLoc);
                        }
                        else if (s.SequenceEqual("TransformTimes"u8))
                        {
                            Float start = ReadFloat(), end = ReadFloat();
                            target.TransformTimes(start, end, tokLoc);
                        }
                        else if (s.SequenceEqual("Texture"u8))
                        {
                            string name = ReadDequotedString();
                            string type = ReadDequotedInterned();
                            string texName = ReadDequotedInterned();
                            target.Texture(name, type, texName, ParseParameters(), tokLoc);
                        }
                        else
                            SyntaxError(tok);
                        break;

                    case (byte)'W':
                        if (s.SequenceEqual("WorldBegin"u8))
                            target.WorldBegin(tokLoc);
                        else if (s.SequenceEqual("WorldEnd"u8) && formatting)
                        {
                            // just swallow it
                        }
                        else
                            SyntaxError(tok);
                        break;

                    default:
                        SyntaxError(tok);
                        break;
                }
            }

            foreach ((AsyncJob<int> job, BasicSceneBuilder importBuilder) in imports)
            {
                job.Wait();

                BasicSceneBuilder? builder = target as BasicSceneBuilder;
                CHECK(builder != null);
                builder!.MergeImported(importBuilder);
            }
        }
    }

    private static void parse(ParserTarget target, Tokenizer t)
    {
        LOG_VERBOSE($"Started parsing {t.loc.filename}");
        Utf8Parser parser = new(target, t);
        parser.Run();
    }

    // Scene Parsing Declarations
    public static void ParseFiles(ParserTarget target, IReadOnlyList<string> filenames)
    {
        static void tokError(string msg, FileLoc? loc) => ErrorExit(loc, msg);

        // Process scene description
        if (filenames.Count == 0)
        {
            // Parse scene from standard input
            Tokenizer? t = Tokenizer.CreateFromFile("-", tokError);
            if (t != null)
                parse(target, t);
        }
        else
        {
            // Parse scene from input files
            foreach (string fn in filenames)
            {
                if (fn != "-")
                    SetSearchDirectory(fn);

                Tokenizer? t = Tokenizer.CreateFromFile(fn, tokError);
                if (t != null)
                    parse(target, t);
            }
        }

        target.EndOfFiles();
    }

    public static void ParseString(ParserTarget target, string str)
    {
        static void tokError(string msg, FileLoc? loc) => ErrorExit(loc, msg);
        Tokenizer t = Tokenizer.CreateFromString(str, tokError);
        parse(target, t);

        target.EndOfFiles();
    }
}

// FormattingParserTarget Definition
public sealed class FormattingParserTarget(bool toPly, bool upgrade, TextWriter? output = null) : ParserTarget
{
    internal readonly TextWriter output = output ?? Console.Out;
    private int catIndentCount = 0;
    private readonly bool toPly = toPly, upgrade = upgrade;
    private readonly SortedDictionary<string, string> definedTextures = new(StringComparer.Ordinal);
    private readonly SortedDictionary<string, string> definedNamedMaterials = new(StringComparer.Ordinal);
    private readonly SortedDictionary<string, ParameterDictionary> namedMaterialDictionaries =
        new(StringComparer.Ordinal);
    private readonly SortedDictionary<string, string> definedObjectInstances = new(StringComparer.Ordinal);

    // (Function-level statics in pbrt.)
    private static int textureRenameCount = 0, namedMaterialRenameCount = 0, objectRenameCount = 0;
    private static int plyCount = 1;

    public string indent(int extra = 0) => new(' ', catIndentCount + 4 * extra);

    private static string F(Float v) => FloatToString(v);

    private void Printf(string s) => output.Write(s);

    // FormattingParserTarget Method Definitions
    public override void Option(string name, string value, FileLoc loc)
    {
        string nName = normalizeArg(name);
        Printf($"{indent()}Option \"{name}\" {value}\n");
    }

    public override void Identity(FileLoc loc) => Printf($"{indent()}Identity\n");

    public override void Translate(Float dx, Float dy, Float dz, FileLoc loc) =>
        Printf($"{indent()}Translate {F(dx)} {F(dy)} {F(dz)}\n");

    public override void Rotate(Float angle, Float ax, Float ay, Float az, FileLoc loc) =>
        Printf($"{indent()}Rotate {F(angle)} {F(ax)} {F(ay)} {F(az)}\n");

    public override void Scale(Float sx, Float sy, Float sz, FileLoc loc) =>
        Printf($"{indent()}Scale {F(sx)} {F(sy)} {F(sz)}\n");

    public override void LookAt(Float ex, Float ey, Float ez, Float lx, Float ly, Float lz, Float ux, Float uy,
                                Float uz, FileLoc loc) =>
        Printf($"{indent()}LookAt {F(ex)} {F(ey)} {F(ez)}\n{indent()}    {F(lx)} {F(ly)} {F(lz)}\n" +
               $"{indent()}    {F(ux)} {F(uy)} {F(uz)}\n");

    public override void ConcatTransform(Float[] transform, FileLoc loc)
    {
        Printf($"{indent()}ConcatTransform [ ");
        for (int i = 0; i < 16; ++i)
            Printf($"{F(transform[i])} ");
        Printf(" ]\n");
    }

    public override void Transform(Float[] transform, FileLoc loc)
    {
        Printf($"{indent()}Transform [ ");
        for (int i = 0; i < 16; ++i)
            Printf($"{F(transform[i])} ");
        Printf(" ]\n");
    }

    public override void CoordinateSystem(string name, FileLoc loc) =>
        Printf($"{indent()}CoordinateSystem \"{name}\"\n");

    public override void CoordSysTransform(string name, FileLoc loc) =>
        Printf($"{indent()}CoordSysTransform \"{name}\"\n");

    public override void ActiveTransformAll(FileLoc loc) => Printf($"{indent()}ActiveTransform All\n");

    public override void ActiveTransformEndTime(FileLoc loc) => Printf($"{indent()}ActiveTransform EndTime\n");

    public override void ActiveTransformStartTime(FileLoc loc) =>
        Printf($"{indent()}ActiveTransform StartTime\n");

    public override void TransformTimes(Float start, Float end, FileLoc loc) =>
        Printf($"{indent()}TransformTimes {F(start)} {F(end)}\n");

    public override void ColorSpace(string n, FileLoc loc) => Printf($"{indent()}ColorSpace \"{n}\"\n");

    public override void PixelFilter(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        string extra = "";
        if (upgrade)
        {
            List<Float> xr = dict.GetFloatArray("xwidth");
            if (xr.Count == 1)
            {
                dict.RemoveFloat("xwidth");
                extra += $"{indent(1)}\"float xradius\" [ {F(xr[0])} ]\n";
            }
            List<Float> yr = dict.GetFloatArray("ywidth");
            if (yr.Count == 1)
            {
                dict.RemoveFloat("ywidth");
                extra += $"{indent(1)}\"float yradius\" [ {F(yr[0])} ]\n";
            }

            if (name == "gaussian")
            {
                List<Float> alpha = dict.GetFloatArray("alpha");
                if (alpha.Count == 1)
                {
                    dict.RemoveFloat("alpha");
                    extra += $"{indent(1)}\"float sigma\" [ {F(1 / FMath.Sqrt(2 * alpha[0]))} ]\n";
                }
            }
        }

        Printf($"{indent()}PixelFilter \"{name}\"\n");
        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    public override void Film(string type, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        string extra = "";
        if (upgrade)
        {
            List<Float> m = dict.GetFloatArray("maxsampleluminance");
            if (m.Count > 0)
            {
                dict.RemoveFloat("maxsampleluminance");
                extra += $"{indent(1)}\"float maxcomponentvalue\" [ {F(m[0])} ]\n";
            }
            List<Float> s = dict.GetFloatArray("scale");
            if (s.Count > 0)
            {
                dict.RemoveFloat("scale");
                extra += $"{indent(1)}\"float iso\" [ {F(100 * s[0])} ]\n";
            }
        }

        if (upgrade && type == "image")
            Printf($"{indent()}Film \"rgb\"\n");
        else
            Printf($"{indent()}Film \"{type}\"\n");
        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    public override void Sampler(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        if (upgrade)
        {
            if (name == "lowdiscrepancy" || name == "02sequence")
                Printf($"{indent()}Sampler \"paddedsobol\"\n");
            else if (name == "maxmindist")
                Printf($"{indent()}Sampler \"pmj02bn\"\n");
            else if (name == "random")
                Printf($"{indent()}Sampler \"independent\"\n");
            else
                Printf($"{indent()}Sampler \"{name}\"\n");
        }
        else
            Printf($"{indent()}Sampler \"{name}\"\n");
        Printf(dict.ToParameterList(catIndentCount));
    }

    public override void Accelerator(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        Printf($"{indent()}Accelerator \"{name}\"\n{dict.ToParameterList(catIndentCount)}");
    }

    public override void Integrator(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        string extra = "";
        if (upgrade)
        {
            dict.RemoveFloat("rrthreshold");

            if (name == "sppm")
            {
                dict.RemoveInt("imagewritefrequency");

                List<int> iterations = dict.GetIntArray("numiterations");
                if (iterations.Count > 0)
                {
                    dict.RemoveInt("numiterations");
                    Warning(loc, "The SPPM integrator no longer takes a \"numiterations\" parameter. " +
                                 "This value is now set via the Sampler's number of pixel samples.");
                }
            }
            string lss = dict.GetOneString("lightsamplestrategy", "");
            if (lss == "spatial")
            {
                dict.RemoveString("lightsamplestrategy");
                extra += indent(1) + "\"string lightsamplestrategy\" \"bvh\"\n";
            }
        }

        if (upgrade && name == "directlighting")
        {
            Printf($"{indent()}Integrator \"path\"\n");
            extra += indent(1) + "\"integer maxdepth\" [ 1 ]\n";
        }
        else
            Printf($"{indent()}Integrator \"{name}\"\n");
        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    public override void Camera(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        if (upgrade && name == "environment")
            Printf($"{indent()}Camera \"spherical\" \"string mapping\" \"equirectangular\"\n");
        else
            Printf($"{indent()}Camera \"{name}\"\n");
        if (upgrade && name == "realistic")
            dict.RemoveBool("simpleweighting");

        Printf(dict.ToParameterList(catIndentCount));
    }

    public override void MakeNamedMedium(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);
        if (upgrade && name == "heterogeneous")
            Printf($"{indent()}MakeNamedMedium \"uniformgrid\"\n{dict.ToParameterList(catIndentCount)}\n");
        else
            Printf($"{indent()}MakeNamedMedium \"{name}\"\n{dict.ToParameterList(catIndentCount)}\n");
    }

    public override void MediumInterface(string insideName, string outsideName, FileLoc loc) =>
        Printf($"{indent()}MediumInterface \"{insideName}\" \"{outsideName}\"\n");

    public override void WorldBegin(FileLoc loc) => Printf("\n\nWorldBegin\n\n");

    public override void AttributeBegin(FileLoc loc)
    {
        Printf($"\n{indent()}AttributeBegin\n");
        catIndentCount += 4;
    }

    public override void AttributeEnd(FileLoc loc)
    {
        catIndentCount -= 4;
        Printf($"{indent()}AttributeEnd\n");
    }

    public override void Attribute(string target, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);
        Printf($"{indent()}Attribute \"{target}\" ");
        if (parameters.Count == 1)
            // just one; put it on the same line
            Printf(dict.ToParameterList(0) + '\n');
        else
            Printf('\n' + dict.ToParameterList(catIndentCount));
    }

    public void TransformBegin(FileLoc loc)
    {
        Warning(loc, "Rewriting \"TransformBegin\" to \"AttributeBegin\".");
        Printf($"{indent()}AttributeBegin\n");
        catIndentCount += 4;
    }

    public void TransformEnd(FileLoc loc)
    {
        catIndentCount -= 4;
        Warning(loc, "Rewriting \"TransformEnd\" to \"AttributeEnd\".");
        Printf($"{indent()}AttributeEnd\n");
    }

    public override void Texture(string name, string type, string texname, List<ParsedParameter> parameters,
                                 FileLoc loc)
    {
        if (upgrade)
        {
            if (definedTextures.ContainsKey(name))
            {
                Warning(loc, $"{name}: renaming multiply-defined texture");
                definedTextures[name] = $"{name}-renamed-{textureRenameCount++}";
            }
            else
                definedTextures[name] = name;
        }

        if (upgrade && texname == "scale")
        {
            // This is easier to do in the raw ParsedParameterVector...
            if (type == "float")
            {
                foreach (ParsedParameter p in parameters)
                {
                    if (p.name == "tex1")
                        p.name = "tex";
                    if (p.name == "tex2")
                        p.name = "scale";
                }
            }
            else
            {
                // more subtle: rename one of them as float, but need one of them
                // to be an RGB and spectrally constant...
                bool foundRGB = false, foundTexture = false;
                foreach (ParsedParameter p in parameters)
                {
                    if (p.name != "tex1" && p.name != "tex2")
                        continue;

                    if (p.type == "rgb")
                    {
                        if (foundRGB)
                        {
                            ErrorExitDeferred(p.loc, "Two \"rgb\" textures found for \"scale\" " +
                                                     $"texture \"{name}\". Please manually edit the file to " +
                                                     "upgrade.");
                            return;
                        }
                        if (p.FloatCount != 3)
                        {
                            ErrorExitDeferred(p.loc, $"Didn't find 3 values for \"rgb\" \"{p.name}\".");
                            return;
                        }
                        if (p.floats[0] != p.floats[1] || p.floats[1] != p.floats[2])
                        {
                            ErrorExitDeferred(p.loc, "Non-constant \"rgb\" value found for " +
                                                     $"\"scale\" texture parameter \"{p.name}\". Please " +
                                                     "manually " + "edit the file to upgrade.");
                            return;
                        }

                        foundRGB = true;
                        p.type = "float";
                        p.name = "scale";
                        p.floats.RemoveRange(1, p.FloatCount - 1);
                    }
                    else
                    {
                        if (foundTexture)
                        {
                            ErrorExitDeferred(p.loc, "Two textures found for \"scale\" " +
                                                     $"texture \"{name}\". Please manually edit the file to " +
                                                     "upgrade.");
                            return;
                        }
                        p.name = "tex";
                        foundTexture = true;
                    }
                }
            }
        }

        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);
        if (upgrade)
            dict.RenameUsedTextures(definedTextures);

        string extra = "";
        if (upgrade)
        {
            if (texname == "imagemap")
            {
                List<bool> tri = dict.GetBoolArray("trilinear");
                if (tri.Count == 1)
                {
                    dict.RemoveBool("trilinear");
                    extra += indent(1) + "\"string filter\" ";
                    extra += tri[0] ? "\"trilinear\"\n" : "\"bilinear\"\n";
                }
            }

            if (texname == "imagemap" || texname == "ptex")
            {
                Float gamma = dict.GetOneFloat("gamma", 0);
                if (gamma != 0)
                {
                    dict.RemoveFloat("gamma");
                    extra += indent(1) + $"\"string encoding \" \"gamma {F(gamma)}\" ";
                }
                else
                {
                    List<bool> gammaBool = dict.GetBoolArray("gamma");
                    if (gammaBool.Count == 1)
                    {
                        dict.RemoveBool("gamma");
                        extra += indent(1) + "\"string encoding\" ";
                        extra += gammaBool[0] ? "\"sRGB\"\n" : "\"linear\"\n";
                    }
                }
            }
        }

        if (upgrade)
        {
            if (type == "color")
                Printf($"{indent()}Texture \"{definedTextures[name]}\" \"spectrum\" \"{texname}\"\n");
            else
                Printf($"{indent()}Texture \"{definedTextures[name]}\" \"{type}\" \"{texname}\"\n");
        }
        else
            Printf($"{indent()}Texture \"{name}\" \"{type}\" \"{texname}\"\n");

        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    private string upgradeMaterialIndex(string name, ParameterDictionary dict, FileLoc loc)
    {
        if (name != "glass" && name != "uber")
            return "";

        string tex = dict.GetTexture("index");
        if (tex.Length > 0)
        {
            if (dict.GetTexture("eta").Length > 0)
            {
                ErrorExitDeferred(loc, $"Material \"{name}\" has both \"index\" and \"eta\" parameters.");
                return "";
            }

            dict.RemoveTexture("index");
            return indent(1) + $"\"texture eta\" \"{tex}\"\n";
        }
        else
        {
            List<Float> index = dict.GetFloatArray("index");
            if (index.Count == 0)
                return "";
            if (index.Count != 1)
            {
                ErrorExitDeferred(loc, "Multiple values provided for \"index\" parameter.");
                return "";
            }
            if (dict.GetFloatArray("eta").Count > 0)
            {
                ErrorExitDeferred(loc, $"Material \"{name}\" has both \"index\" and \"eta\" parameters.");
                return "";
            }

            Float value = index[0];
            dict.RemoveFloat("index");
            return indent(1) + $"\"float eta\" [ {F(value)} ]\n";
        }
    }

    private string upgradeMaterial(ref string name, ParameterDictionary dict, FileLoc loc)
    {
        string extra = upgradeMaterialIndex(name, dict, loc);

        dict.RenameParameter("bumpmap", "displacement");

        string matName = name;
        bool removeParamSilentIfConstant(string paramName, Float value)
        {
            RGB? rgb = dict.GetOneRGB(paramName);
            bool matches = rgb.HasValue && rgb.Value.r == value && rgb.Value.g == value && rgb.Value.b == value;

            if (!matches && dict.GetSpectrumArray(paramName, SpectrumType.Unbounded).Count > 0)
                Warning(loc, "Parameter is being removed when converting " +
                             $"to \"{matName}\" material: {dict.ToParameterDefinition(paramName)}");
            dict.RemoveSpectrum(paramName);
            dict.RemoveTexture(paramName);
            return matches;
        }

        if (name == "uber")
        {
            name = matName = "coateddiffuse";
            if (removeParamSilentIfConstant("Ks", 0))
            {
                name = matName = "diffuse";
                dict.RemoveFloat("eta");
                dict.RemoveFloat("roughness");
            }
            removeParamSilentIfConstant("Kr", 0);
            removeParamSilentIfConstant("Kt", 0);
            dict.RenameParameter("Kd", "reflectance");

            if (dict.GetTexture("opacity").Length > 0)
            {
                ErrorExitDeferred(loc, "Non-opaque \"opacity\" texture in \"uber\" " +
                                       "material not supported " + "in pbrt-v4. Please edit the file manually.");
                return "";
            }

            if (dict.GetSpectrumArray("opacity", SpectrumType.Unbounded).Count == 0)
                return "";

            RGB? opacity = dict.GetOneRGB("opacity");
            if (opacity.HasValue && opacity.Value.r == 1 && opacity.Value.g == 1 && opacity.Value.b == 1)
            {
                dict.RemoveSpectrum("opacity");
                return "";
            }

            ErrorExitDeferred(loc, "A non-opaque \"opacity\" in the \"uber\" " + "material is not supported " +
                                   "in pbrt-v4. Please edit the file manually.");
        }
        else if (name == "mix")
        {
            // Convert the amount to a scalar
            RGB? rgb = dict.GetOneRGB("amount");
            if (rgb.HasValue)
            {
                RGB c = rgb.Value;
                if (c.r == c.g && c.g == c.b)
                    extra += indent(1) + $"\"float amount\" [ {F(c.r)} ]\n";
                else
                {
                    Float avg = (c.r + c.g + c.b) / 3;
                    Warning(loc, $"Changing RGB \"amount\" ({F(c.r)}, {F(c.g)}, {F(c.b)}) to scalar average {F(avg)}");
                    extra += indent(1) + $"\"float amount\" [ {F(avg)} ]\n";
                }
            }
            else if (dict.GetSpectrumArray("amount", SpectrumType.Unbounded).Count > 0)
                ErrorExitDeferred(loc, "Unable to update non-RGB spectrum \"amount\" to a scalar: " +
                                       dict.ToParameterDefinition("amount"));

            dict.RemoveSpectrum("amount");

            // And rename...
            string m1 = dict.GetOneString("namedmaterial1", "");
            if (m1.Length == 0)
                ErrorExitDeferred(loc, "Didn't find \"namedmaterial1\" parameter for \"mix\" material.");
            dict.RemoveString("namedmaterial1");

            string m2 = dict.GetOneString("namedmaterial2", "");
            if (m2.Length == 0)
                ErrorExitDeferred(loc, "Didn't find \"namedmaterial2\" parameter for \"mix\" material.");
            dict.RemoveString("namedmaterial2");

            // Note: swapped order vs pbrt-v3!
            extra += indent(1) + $"\"string materials\" [ \"{m2}\" \"{m1}\" ]\n";
        }
        else if (name == "substrate")
        {
            name = matName = "coateddiffuse";
            removeParamSilentIfConstant("Ks", 1);
            dict.RenameParameter("Kd", "reflectance");
        }
        else if (name == "glass")
        {
            name = matName = "dielectric";
            removeParamSilentIfConstant("Kr", 1);
            removeParamSilentIfConstant("Kt", 1);
        }
        else if (name == "plastic")
        {
            name = matName = "coateddiffuse";
            if (removeParamSilentIfConstant("Ks", 0))
            {
                name = matName = "diffuse";
                dict.RemoveFloat("roughness");
                dict.RemoveFloat("eta");
            }
            dict.RenameParameter("Kd", "reflectance");
        }
        else if (name == "fourier")
            Warning(loc, "\"fourier\" material is no longer supported. (But there " + "is \"measured\"!)");
        else if (name == "kdsubsurface")
        {
            name = "subsurface";
            dict.RenameParameter("Kd", "reflectance");
        }
        else if (name == "matte")
        {
            name = "diffuse";
            dict.RenameParameter("Kd", "reflectance");
            dict.RemoveFloat("sigma");
            dict.RemoveTexture("sigma");
        }
        else if (name == "metal")
        {
            name = matName = "conductor";
            removeParamSilentIfConstant("Kr", 1);
        }
        else if (name == "translucent")
        {
            name = matName = "diffusetransmission";

            dict.RenameParameter("Kd", "transmittance");

            removeParamSilentIfConstant("reflect", 0);
            removeParamSilentIfConstant("transmit", 1);

            removeParamSilentIfConstant("Ks", 0);
            dict.RemoveFloat("roughness");
        }
        else if (name == "mirror")
        {
            name = matName = "conductor";
            extra += indent(1) + "\"float roughness\" [ 0 ]\n";
            extra += indent(1) + "\"spectrum eta\" [ \"metal-Ag-eta\" ]\n";
            extra += indent(1) + "\"spectrum k\" [ \"metal-Ag-k\" ]\n";

            removeParamSilentIfConstant("Kr", 0);
        }
        else if (name == "disney")
        {
            name = "diffuse";
            dict.RenameParameter("color", "reflectance");
        }
        else if (name == "hair")
            dict.RenameParameter("color", "reflectance");
        else if (name.Length == 0 || name == "none")
            name = "interface";

        return extra;
    }

    public override void Material(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);
        if (upgrade)
            dict.RenameUsedTextures(definedTextures);

        string extra = "";
        string newName = name;
        if (upgrade)
            extra = upgradeMaterial(ref newName, dict, loc);

        Printf($"{indent()}Material \"{newName}\"\n");
        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    public override void MakeNamedMaterial(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        if (upgrade)
        {
            dict.RenameUsedTextures(definedTextures);

            if (definedNamedMaterials.ContainsKey(name))
            {
                Warning(loc, $"{name}: renaming multiply-defined named material");
                definedNamedMaterials[name] = $"{name}-renamed-{namedMaterialRenameCount++}";
            }
            else
                definedNamedMaterials[name] = name;
            Printf($"{indent()}MakeNamedMaterial \"{definedNamedMaterials[name]}\"\n");
        }
        else
            Printf($"{indent()}MakeNamedMaterial \"{name}\"\n");

        string extra = "";
        if (upgrade)
        {
            string matName = dict.GetOneString("type", "");
            extra = upgradeMaterial(ref matName, dict, loc);
            dict.RemoveString("type");
            extra = indent(1) + $"\"string type\" [ \"{matName}\" ]\n" + extra;
        }
        Printf(extra + dict.ToParameterList(catIndentCount));

        if (upgrade)
            namedMaterialDictionaries[definedNamedMaterials[name]] = dict;
    }

    public override void NamedMaterial(string name, FileLoc loc) => Printf($"{indent()}NamedMaterial \"{name}\"\n");

    private static bool upgradeRGBToScale(ParameterDictionary dict, string name, ref Float totalScale)
    {
        List<Spectrum> s = dict.GetSpectrumArray(name, SpectrumType.Unbounded);
        if (s.Count == 0)
            return true;

        RGB? rgb = dict.GetOneRGB(name);
        if (!rgb.HasValue || rgb.Value.r != rgb.Value.g || rgb.Value.g != rgb.Value.b)
            return false;

        totalScale *= rgb.Value.r;
        dict.RemoveSpectrum(name);
        return true;
    }

    private string upgradeMapname(ParameterDictionary dict)
    {
        string n = dict.GetOneString("mapname", "");
        if (n.Length == 0)
            return "";

        dict.RemoveString("mapname");
        return indent(1) + $"\"string filename\" \"{n}\"\n";
    }

    public override void LightSource(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        Printf($"{indent()}LightSource \"{name}\"\n");

        string extra = "";
        if (upgrade)
        {
            Float totalScale = 1;
            if (!upgradeRGBToScale(dict, "scale", ref totalScale))
            {
                ErrorExitDeferred(dict.loc("scale"), "In pbrt-v4, \"scale\" is a \"float\" parameter " +
                                                     "to light sources. " + "Please modify your scene file manually.");
                return;
            }
            dict.RemoveInt("samples");

            if (dict.GetOneString("mapname", "").Length > 0)
            {
                if (name == "infinite" && !upgradeRGBToScale(dict, "L", ref totalScale))
                {
                    ErrorExitDeferred(dict.loc("L"), "Non-constant \"L\" is no longer supported with " +
                                                     "\"mapname\" for " +
                                                     "the \"infinite\" light source. Please upgrade your scene " +
                                                     "file manually.");
                    return;
                }
                else if (name == "projection" && !upgradeRGBToScale(dict, "I", ref totalScale))
                {
                    ErrorExitDeferred(dict.loc("I"), "\"I\" is no longer supported with \"mapname\" for " +
                                                     "the \"projection\" light source. Please upgrade your scene " +
                                                     "file manually.");
                    return;
                }
            }

            totalScale *= dict.UpgradeBlackbody("I");
            totalScale *= dict.UpgradeBlackbody("L");

            // Do this after we've handled infinite "L" with a map, since
            // it removes the "mapname" parameter from the dictionary.
            extra += upgradeMapname(dict);

            if (totalScale != 1)
            {
                totalScale *= dict.GetOneFloat("scale", 1f);
                dict.RemoveFloat("scale");
                Printf($"{indent(1)}\"float scale\" [{F(totalScale)}]\n");
            }
        }

        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    public override void AreaLightSource(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);
        string extra = "";
        Float totalScale = 1;
        if (upgrade)
        {
            if (!upgradeRGBToScale(dict, "scale", ref totalScale))
            {
                ErrorExitDeferred(dict.loc("scale"), "In pbrt-v4, \"scale\" is a \"float\" parameter " +
                                                     "to light sources. " + "Please modify your scene file manually.");
                return;
            }

            totalScale *= dict.UpgradeBlackbody("L");

            if (name == "area")
                Printf($"{indent()}AreaLightSource \"diffuse\"\n");
            else
                Printf($"{indent()}AreaLightSource \"{name}\"\n");
            dict.RemoveInt("nsamples");
        }
        else
            Printf($"{indent()}AreaLightSource \"{name}\"\n");

        if (totalScale != 1)
            Printf($"{indent(1)}\"float scale\" [{F(totalScale)}]\n");
        Printf(extra + dict.ToParameterList(catIndentCount));
    }

    private string upgradeTriMeshUVs(ParameterDictionary dict)
    {
        List<Point2f> uv = dict.GetPoint2fArray("st");
        if (uv.Count > 0)
            dict.RemovePoint2f("st");
        else
        {
            void upgradeFloatArray(string name)
            {
                List<Float> fuv = dict.GetFloatArray(name);
                if (fuv.Count == 0)
                    return;

                List<Point2f> tempUVs = new(fuv.Count / 2);
                for (int i = 0; i < fuv.Count / 2; ++i)
                    tempUVs.Add(new Point2f(fuv[2 * i], fuv[2 * i + 1]));
                dict.RemoveFloat(name);
                uv = tempUVs;
            }
            upgradeFloatArray("uv");
            upgradeFloatArray("st");
        }

        if (uv.Count == 0)
            return "";

        StringBuilder s = new(indent(1) + "\"point2 uv\" [ ");
        for (int i = 0; i < uv.Count; ++i)
        {
            s.Append($"{F(uv[i].x)} {F(uv[i].y)} ");
            if ((i + 1) % 4 == 0)
            {
                s.Append('\n');
                s.Append(indent(2));
            }
        }
        s.Append("]\n");
        return s.ToString();
    }

    public override void Shape(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, RGBColorSpace.sRGB);

        if (toPly && name == "trianglemesh")
        {
            List<int> vi = dict.GetIntArray("indices");

            if (vi.Count < 500)
            {
                // It's a small mesh; don't bother with a PLY file after all.
                Printf($"{indent()}Shape \"{name}\"\n");
                Printf(dict.ToParameterList(catIndentCount));
            }
            else
            {
                Transform identity = new();
                TriangleMesh? mesh = Triangle.CreateMesh(identity, false, dict, loc, requireValidIndices: true);
                if (mesh == null)
                    ErrorExit(loc, $"{name}: unable to create shape.");
                string plyPrefix = Environment.GetEnvironmentVariable("PLY_PREFIX") ?? "mesh";
                string fn = $"{plyPrefix}_{plyCount++:00000}.ply";
                if (!mesh.WritePLY(fn))
                    ErrorExit(loc, $"{fn}: unable to write PLY file.");

                dict.RemoveInt("indices");
                dict.RemovePoint3f("P");
                dict.RemovePoint2f("uv");
                dict.RemoveNormal3f("N");
                dict.RemoveVector3f("S");
                dict.RemoveInt("faceIndices");

                Printf($"{indent()}Shape \"plymesh\" \"string filename\" \"{fn}\"\n");
                Printf(dict.ToParameterList(catIndentCount));
            }
            return;
        }

        Printf($"{indent()}Shape \"{name}\"\n");

        if (upgrade)
        {
            if (name == "trianglemesh")
            {
                // Remove indices if they're [0 1 2] and we have a single triangle
                List<int> indices = dict.GetIntArray("indices");
                if (indices.Count == 3 && dict.GetPoint3fArray("P").Count == 3 && indices[0] == 0 &&
                    indices[1] == 1 && indices[2] == 2)
                    dict.RemoveInt("indices");
            }

            if (name == "bilinearmesh")
            {
                // Remove indices if they're [0 1 2 3] and we have a single blp
                List<int> indices = dict.GetIntArray("indices");
                if (indices.Count == 4 && dict.GetPoint3fArray("P").Count == 4 && indices[0] == 0 &&
                    indices[1] == 1 && indices[2] == 2 && indices[3] == 3)
                    dict.RemoveInt("indices");
            }

            if (name == "loopsubdiv")
            {
                List<int> levels = dict.GetIntArray("nlevels");
                if (levels.Count > 0)
                {
                    Printf($"{indent(1)}\"integer levels\" [ {levels[0]} ]\n");
                    dict.RemoveInt("nlevels");
                }
            }
            if (name == "trianglemesh" || name == "plymesh")
            {
                dict.RemoveBool("discarddegenerateUVs");
                dict.RemoveTexture("shadowalpha");
            }

            if (name == "trianglemesh")
            {
                string extra = upgradeTriMeshUVs(dict);
                Printf(extra);
            }

            dict.RenameParameter("Kd", "reflectance");
        }

        Printf(dict.ToParameterList(catIndentCount));
    }

    public override void ReverseOrientation(FileLoc loc) => Printf($"{indent()}ReverseOrientation\n");

    public override void ObjectBegin(string name, FileLoc loc)
    {
        if (upgrade)
        {
            if (definedObjectInstances.ContainsKey(name))
            {
                Warning(loc, $"{name}: renaming multiply-defined object instance");
                definedObjectInstances[name] = $"{name}-renamed-{objectRenameCount++}";
            }
            else
                definedObjectInstances[name] = name;
            Printf($"{indent()}ObjectBegin \"{definedObjectInstances[name]}\"\n");
        }
        else
            Printf($"{indent()}ObjectBegin \"{name}\"\n");
    }

    public override void ObjectEnd(FileLoc loc) => Printf($"{indent()}ObjectEnd\n");

    public override void ObjectInstance(string name, FileLoc loc)
    {
        if (upgrade)
        {
            if (!definedObjectInstances.TryGetValue(name, out string? renamed))
                // this is legit if we're upgrading multiple files separately...
                Printf($"{indent()}ObjectInstance \"{name}\"\n");
            else
                // use the most recent renaming of it
                Printf($"{indent()}ObjectInstance \"{renamed}\"\n");
        }
        else
            Printf($"{indent()}ObjectInstance \"{name}\"\n");
    }

    // (pbrt does this check in FormattingParserTarget's destructor.)
    public override void EndOfFiles()
    {
        output.Flush();
        if (errorExit)
            ErrorExit("Fatal errors during scene updating.");
    }
}
