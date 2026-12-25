// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// PLY reading and writing for Mesh.cs: a C# port of the parts of RPly
// (src/ext/rply/rply.cpp, by Diego Nehab, MIT license) that pbrt uses,
// including pbrt's addition of reading gzipped files (names ending in .gz).
//
// As in RPly, values are passed to read callbacks as doubles; for list
// properties the callback is first called with the list length
// (valueIndex == -1) and then once per value. Writes take values in file
// order, one ply_write() per value. strtod()'s hex floats aren't supported
// in ASCII files.

using System.Buffers.Binary;
using System.Globalization;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;

namespace Pbrt;

internal enum PlyStorageMode { BigEndian, LittleEndian, Ascii, Default }

// (Order matches RPly's e_ply_type and its type names.)
internal enum PlyType
{
    Int8, UInt8, Int16, UInt16, Int32, UInt32, Float32, Float64,
    Char, UChar, Short, UShort, Int, UInt, Float, Double, List
}

internal sealed class PlyArgument
{
    public PlyElement element = null!;
    public PlyProperty property = null!;
    public long instanceIndex;
    public long length;
    public long valueIndex;
    public double value;
}

internal sealed class PlyProperty(string name)
{
    public readonly string name = name;
    public PlyType type, lengthType, valueType;
    public Func<PlyArgument, bool>? readCb;
}

internal sealed class PlyElement(string name, long nInstances)
{
    public readonly string name = name;
    public readonly long nInstances = nInstances;
    public readonly List<PlyProperty> properties = [];
}

internal sealed class PlyFile
{
    private static readonly string[] storageModeNames = ["binary_big_endian", "binary_little_endian", "ascii"];
    private static readonly string[] typeNames =
    [
        "int8", "uint8", "int16", "uint16", "int32", "uint32", "float32", "float64",
        "char", "uchar", "short", "ushort", "int", "uint", "float", "double", "list"
    ];

    private readonly Action<string> errorCb;
    private readonly List<PlyElement> elements = [];
    private readonly List<string> comments = [], objInfos = [];
    private PlyStorageMode storageMode;

    // Reading
    private readonly byte[] data = [];
    private int pos;

    // Writing
    private readonly Stream? output;
    private int wElement, wProperty, wInstanceIndex;
    private long wValueIndex, wLength;

    private PlyFile(Action<string> errorCb, byte[] data)
    {
        this.errorCb = errorCb;
        this.data = data;
    }

    private PlyFile(Action<string> errorCb, Stream output, PlyStorageMode storageMode)
    {
        this.errorCb = errorCb;
        this.output = output;
        this.storageMode = storageMode;
    }

    public IReadOnlyList<PlyElement> Elements => elements;
    public IReadOnlyList<string> Comments => comments;
    public IReadOnlyList<string> ObjInfos => objInfos;

    private static void DefaultErrorCb(string message) => Console.Error.WriteLine($"RPly: {message}");

    // ---- Reading ----

    public static PlyFile? Open(string name, Action<string>? errorCb)
    {
        errorCb ??= DefaultErrorCb;
        byte[] data;
        try
        {
            // Is it gzipped?
            if (name.Length > 3 && name[^3] == '.' && char.ToLower(name[^2]) == 'g' &&
                char.ToLower(name[^1]) == 'z')
            {
                using FileStream fs = File.OpenRead(name);
                int capacity = 0;
                if (fs.CanSeek && fs.Length >= 18)
                {
                    fs.Seek(-4, SeekOrigin.End);
                    Span<byte> isizeBuf = stackalloc byte[4];
                    if (fs.Read(isizeBuf) == 4)
                    {
                        uint isize = BinaryPrimitives.ReadUInt32LittleEndian(isizeBuf);
                        if (isize > 0 && isize <= 256u * 1024u * 1024u)
                            capacity = (int)isize;
                    }
                    fs.Seek(0, SeekOrigin.Begin);
                }
                using GZipStream gz = new(fs, CompressionMode.Decompress);
                using MemoryStream ms = capacity > 0 ? new(capacity) : new();
                gz.CopyTo(ms);
                data = ms.Length == ms.Capacity ? ms.GetBuffer() : ms.ToArray();
            }
            else
                data = File.ReadAllBytes(name);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            errorCb("Unable to open file");
            return null;
        }
        return new PlyFile(errorCb, data);
    }

    // Reads the next whitespace-separated word, or null at the end of the
    // data. Like RPly, the character that ends the word is consumed.
    private string? ReadWord()
    {
        while (pos < data.Length && IsBlank(data[pos]))
            ++pos;
        if (pos >= data.Length)
        {
            errorCb("Unexpected end of file");
            return null;
        }
        int start = pos;
        while (pos < data.Length && !IsBlank(data[pos]))
            ++pos;
        string word = Encoding.Latin1.GetString(data, start, pos - start);
        if (pos < data.Length)
            ++pos;
        return word;
    }

    private static bool IsBlank(byte c) => c == ' ' || c == '\n' || c == '\r' || c == '\t';

    // Reads the rest of the current line.
    private string? ReadLine()
    {
        int end = Array.IndexOf(data, (byte)'\n', pos);
        if (end < 0)
        {
            errorCb("Unexpected end of file");
            return null;
        }
        string line = Encoding.Latin1.GetString(data, pos, end - pos);
        pos = end + 1;
        return line;
    }

    public bool ReadHeader()
    {
        // Check if it is ply
        if (data.Length < 4 || data[0] != 'p' || data[1] != 'l' || data[2] != 'y' ||
            !char.IsWhiteSpace((char)data[3]))
        {
            errorCb(data.Length == 0 ? "Unable to read magic number from file" : "Wrong magic number. Expected 'ply'");
            return false;
        }
        // Figure out if we have to skip the extra character after the header
        // when we reach the binary part of file
        bool rn = data[3] == '\r' && data.Length > 4 && data[4] == '\n';
        pos = 3;

        string? word = ReadWord();
        if (word == null)
            return false;
        // Parse file format
        if (!ReadHeaderFormat(ref word))
        {
            errorCb("Invalid file format");
            return false;
        }
        // Parse elements, comments or obj_infos until the end of header
        while (word != "end_header")
        {
            int r = ReadHeaderComment(ref word);
            if (r == 0)
                r = ReadHeaderElement(ref word);
            if (r == 0)
                r = ReadHeaderObjInfo(ref word);
            if (r < 0)
                return false;
            if (r == 0)
            {
                errorCb($"Unexpected token '{word}'");
                return false;
            }
        }
        // Skip extra character?
        if (rn)
        {
            if (pos >= data.Length)
            {
                errorCb("Unexpected end of file");
                return false;
            }
            ++pos;
        }
        return true;
    }

    private bool ReadHeaderFormat(ref string? word)
    {
        if (word != "format")
            return false;
        if ((word = ReadWord()) == null)
            return false;
        int mode = Array.IndexOf(storageModeNames, word);
        if (mode < 0)
            return false;
        storageMode = (PlyStorageMode)mode;
        if ((word = ReadWord()) == null || word != "1.0")
            return false;
        return (word = ReadWord()) != null;
    }

    // These return 1 if the token was handled, 0 if it isn't theirs and -1
    // on errors.
    private int ReadHeaderComment(ref string? word)
    {
        if (word != "comment")
            return 0;
        string? line = ReadLine();
        if (line == null)
            return -1;
        comments.Add(line);
        return (word = ReadWord()) != null ? 1 : -1;
    }

    private int ReadHeaderObjInfo(ref string? word)
    {
        if (word != "obj_info")
            return 0;
        string? line = ReadLine();
        if (line == null)
            return -1;
        objInfos.Add(line);
        return (word = ReadWord()) != null ? 1 : -1;
    }

    private int ReadHeaderProperty(ref string? word)
    {
        // Make sure it is a property
        if (word != "property")
            return 0;
        // Get property type
        if ((word = ReadWord()) == null)
            return -1;
        int type = Array.IndexOf(typeNames, word);
        if (type < 0)
            return 0;
        int lengthType = 0, valueType = 0;
        if (type == (int)PlyType.List)
        {
            // If it's a list, we need the base types
            if ((word = ReadWord()) == null)
                return -1;
            if ((lengthType = Array.IndexOf(typeNames, word)) < 0)
                return 0;
            if ((word = ReadWord()) == null)
                return -1;
            if ((valueType = Array.IndexOf(typeNames, word)) < 0)
                return 0;
        }
        // Get property name
        if ((word = ReadWord()) == null)
            return -1;
        elements[^1].properties.Add(new PlyProperty(word)
        {
            type = (PlyType)type, lengthType = (PlyType)lengthType, valueType = (PlyType)valueType
        });
        return (word = ReadWord()) != null ? 1 : -1;
    }

    private int ReadHeaderElement(ref string? word)
    {
        if (word != "element")
            return 0;
        // Get element name
        string? name = ReadWord();
        if (name == null)
            return -1;
        // Get number of elements of this type (sscanf("%ld"))
        if ((word = ReadWord()) == null)
            return -1;
        int n = 0;
        if (n < word.Length && (word[n] == '-' || word[n] == '+'))
            ++n;
        while (n < word.Length && char.IsAsciiDigit(word[n]))
            ++n;
        if (!long.TryParse(word.AsSpan(0, n), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture,
                           out long nInstances))
        {
            errorCb($"Expected number got '{word}'");
            return -1;
        }
        elements.Add(new PlyElement(name, nInstances));
        // Get all properties for this element
        if ((word = ReadWord()) == null)
            return -1;
        while (true)
        {
            int r = ReadHeaderProperty(ref word);
            if (r == 0)
                r = ReadHeaderComment(ref word);
            if (r == 0)
                r = ReadHeaderObjInfo(ref word);
            if (r < 0)
                return -1;
            if (r == 0)
                break;
        }
        return 1;
    }

    // Returns the element's number of instances, or 0 if the element or
    // property isn't there.
    public long SetReadCb(string elementName, string propertyName, Func<PlyArgument, bool>? readCb)
    {
        PlyElement? element = elements.Find(e => e.name == elementName);
        PlyProperty? property = element?.properties.Find(p => p.name == propertyName);
        if (property == null)
            return 0;
        property.readCb = readCb;
        return element!.nInstances;
    }

    private readonly struct ActiveScalarProp(PlyProperty prop, Func<PlyArgument, bool> cb, int offset, PlyType baseType)
    {
        public readonly PlyProperty prop = prop;
        public readonly Func<PlyArgument, bool> cb = cb;
        public readonly int offset = offset;
        public readonly PlyType baseType = baseType;
    }

    private readonly struct PropSpec(PlyProperty prop)
    {
        public readonly PlyProperty prop = prop;
        public readonly Func<PlyArgument, bool>? cb = prop.readCb;
        public readonly bool isList = prop.type == PlyType.List;
        public readonly PlyType baseType = prop.type == PlyType.List ? PlyType.List : BaseType(prop.type);
        public readonly int size = prop.type == PlyType.List ? 0 : Size(prop.type);
        public readonly PlyType lenBaseType = prop.type == PlyType.List ? BaseType(prop.lengthType) : PlyType.Int8;
        public readonly int lenSize = prop.type == PlyType.List ? Size(prop.lengthType) : 0;
        public readonly PlyType valBaseType = prop.type == PlyType.List ? BaseType(prop.valueType) : PlyType.Int8;
        public readonly int valSize = prop.type == PlyType.List ? Size(prop.valueType) : 0;
    }

    public bool Read()
    {
        PlyArgument argument = new();
        bool isBinaryLE = storageMode == PlyStorageMode.LittleEndian && BitConverter.IsLittleEndian;
        bool isAscii = storageMode == PlyStorageMode.Ascii;

        // For each element type
        foreach (PlyElement element in elements)
        {
            long nInstances = element.nInstances;
            if (nInstances == 0)
                continue;

            argument.element = element;
            int nProps = element.properties.Count;

            if (!isAscii)
            {
                bool allScalar = true, anyCb = false, allActiveFloat32 = true;
                int rowBytes = 0;
                for (int i = 0; i < nProps; ++i)
                {
                    PlyProperty prop = element.properties[i];
                    if (prop.type == PlyType.List)
                        allScalar = false;
                    else
                        rowBytes += Size(prop.type);
                    if (prop.readCb != null)
                    {
                        anyCb = true;
                        if (prop.type == PlyType.List || BaseType(prop.type) != PlyType.Float32)
                            allActiveFloat32 = false;
                    }
                }

                // O(1) skip for binary scalar elements with no callbacks.
                if (allScalar && !anyCb)
                {
                    long totalBytes = nInstances * rowBytes;
                    if (totalBytes <= data.Length - pos)
                    {
                        pos += (int)totalBytes;
                        continue;
                    }
                }

                // Fast path: binary little-endian fixed-stride scalar element (e.g. vertex).
                if (allScalar && isBinaryLE)
                {
                    long totalBytes = nInstances * rowBytes;
                    if (totalBytes <= data.Length - pos)
                    {
                        if (!ReadBinaryLEScalarElement(element, rowBytes, allActiveFloat32, argument))
                            return false;
                        pos += (int)totalBytes;
                        continue;
                    }
                }

                // Fast path: binary little-endian face element (list uint8 int32/uint32 [+ scalar int32]).
                if (!allScalar && isBinaryLE && (nProps == 1 || nProps == 2))
                {
                    PlyProperty p0 = element.properties[0];
                    if (p0.type == PlyType.List && BaseType(p0.lengthType) == PlyType.UInt8 &&
                        BaseType(p0.valueType) is PlyType.Int32 or PlyType.UInt32 &&
                        (nProps == 1 || (element.properties[1].type != PlyType.List &&
                                         BaseType(element.properties[1].type) == PlyType.Int32)))
                    {
                        if (!ReadBinaryLEFaceElement(element, argument))
                            return false;
                        continue;
                    }
                }
            }

            // Pre-resolved general path (ASCII, big-endian, or unusual layouts).
            PropSpec[] specs = new PropSpec[nProps];
            for (int i = 0; i < nProps; ++i)
                specs[i] = new PropSpec(element.properties[i]);

            for (long j = 0; j < nInstances; j++)
            {
                argument.instanceIndex = j;
                for (int k = 0; k < nProps; ++k)
                {
                    ref readonly PropSpec spec = ref specs[k];
                    argument.property = spec.prop;
                    if (!ReadPropertySpec(element, in spec, argument, isAscii))
                        return false;
                }
            }
        }
        return true;
    }

    private bool ReadBinaryLEScalarElement(PlyElement element, int rowBytes, bool allActiveFloat32, PlyArgument argument)
    {
        int activeCount = 0;
        foreach (PlyProperty p in element.properties)
            if (p.readCb != null)
                ++activeCount;

        ActiveScalarProp[] active = new ActiveScalarProp[activeCount];
        int off = 0, ai = 0;
        foreach (PlyProperty p in element.properties)
        {
            if (p.readCb != null)
                active[ai++] = new ActiveScalarProp(p, p.readCb, off, BaseType(p.type));
            off += Size(p.type);
        }

        argument.length = 1;
        argument.valueIndex = 0;
        long nInstances = element.nInstances;
        ref byte rowRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(data), pos);

        if (allActiveFloat32)
        {
            for (long j = 0; j < nInstances; ++j)
            {
                argument.instanceIndex = j;
                for (int k = 0; k < activeCount; ++k)
                {
                    ref readonly ActiveScalarProp ap = ref active[k];
                    argument.property = ap.prop;
                    argument.value = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref rowRef, ap.offset));
                    if (!ap.cb(argument))
                    {
                        errorCb("Aborted by user");
                        return false;
                    }
                }
                rowRef = ref Unsafe.Add(ref rowRef, rowBytes);
            }
        }
        else
        {
            for (long j = 0; j < nInstances; ++j)
            {
                argument.instanceIndex = j;
                for (int k = 0; k < activeCount; ++k)
                {
                    ref readonly ActiveScalarProp ap = ref active[k];
                    argument.property = ap.prop;
                    argument.value = ReadBinaryLEValue(ap.baseType, ref Unsafe.Add(ref rowRef, ap.offset));
                    if (!ap.cb(argument))
                    {
                        errorCb("Aborted by user");
                        return false;
                    }
                }
                rowRef = ref Unsafe.Add(ref rowRef, rowBytes);
            }
        }
        return true;
    }

    private bool ReadBinaryLEFaceElement(PlyElement element, PlyArgument argument)
    {
        PlyProperty p0 = element.properties[0];
        Func<PlyArgument, bool>? cb0 = p0.readCb;
        bool valIsUInt32 = BaseType(p0.valueType) == PlyType.UInt32;
        bool hasP1 = element.properties.Count == 2;
        PlyProperty? p1 = hasP1 ? element.properties[1] : null;
        Func<PlyArgument, bool>? cb1 = p1?.readCb;

        ref byte dRef = ref MemoryMarshal.GetArrayDataReference(data);
        int p = pos, end = data.Length;
        long nInstances = element.nInstances;

        for (long j = 0; j < nInstances; ++j)
        {
            argument.instanceIndex = j;
            argument.property = p0;
            if (p >= end)
            {
                pos = p;
                errorCb($"Error reading '{p0.name}' of '{element.name}' number {j}");
                return false;
            }
            int len = Unsafe.Add(ref dRef, p++);
            argument.length = len;
            argument.valueIndex = -1;
            argument.value = len;
            if (cb0 != null && !cb0(argument))
            {
                pos = p;
                errorCb("Aborted by user");
                return false;
            }

            int byteCount = len * 4;
            if (byteCount <= end - p)
            {
                if (cb0 != null)
                {
                    if (!valIsUInt32)
                    {
                        for (int l = 0; l < len; ++l)
                        {
                            argument.valueIndex = l;
                            argument.value = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, p + 4 * l));
                            if (!cb0(argument))
                            {
                                pos = p + 4 * (l + 1);
                                errorCb("Aborted by user");
                                return false;
                            }
                        }
                    }
                    else
                    {
                        for (int l = 0; l < len; ++l)
                        {
                            argument.valueIndex = l;
                            argument.value = Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref dRef, p + 4 * l));
                            if (!cb0(argument))
                            {
                                pos = p + 4 * (l + 1);
                                errorCb("Aborted by user");
                                return false;
                            }
                        }
                    }
                }
                p += byteCount;
            }
            else
            {
                // Truncated list: advance element-by-element to report exact error index.
                for (int l = 0; l < len; ++l)
                {
                    if (p + 4 > end)
                    {
                        pos = p;
                        errorCb($"Error reading value number {l + 1} of '{p0.name}' of " +
                                $"'{element.name}' number {j}");
                        return false;
                    }
                    argument.valueIndex = l;
                    argument.value = valIsUInt32
                        ? Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref dRef, p))
                        : Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, p));
                    p += 4;
                    if (cb0 != null && !cb0(argument))
                    {
                        pos = p;
                        errorCb("Aborted by user");
                        return false;
                    }
                }
            }

            if (hasP1)
            {
                argument.property = p1!;
                argument.length = 1;
                argument.valueIndex = 0;
                if (p + 4 > end)
                {
                    pos = p;
                    errorCb($"Error reading '{p1!.name}' of '{element.name}' number {j}");
                    return false;
                }
                int fval = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, p));
                p += 4;
                argument.value = fval;
                if (cb1 != null && !cb1(argument))
                {
                    pos = p;
                    errorCb("Aborted by user");
                    return false;
                }
            }
        }
        pos = p;
        return true;
    }

    // Internal bulk binary little-endian PLY reader directly into TriQuadMesh lists
    // (bypasses per-property callbacks and intermediate Float[] buffers).
    // Returns false without modifying pos or output lists if the file does not match
    // the fast binary little-endian Float32-vertex / UInt8+(Int32|UInt32)-face layout.
    internal bool TryReadBinaryTriQuadMesh(
        List<Point3f> p, List<Normal3f> n, List<Point2f> uv,
        List<int> triFaceIndices, List<int> quadFaceIndices,
        List<int> triIndices, List<int> quadIndices,
        Action<string>? onWarning = null)
    {
        if (storageMode != PlyStorageMode.LittleEndian || !BitConverter.IsLittleEndian)
            return false;

        int vertexElemIdx = -1, faceElemIdx = -1;
        for (int i = 0; i < elements.Count; ++i)
        {
            if (elements[i].name == "vertex")
                vertexElemIdx = i;
            else if (elements[i].name == "face")
                faceElemIdx = i;
        }
        if (vertexElemIdx < 0 || faceElemIdx < 0)
            return false;

        PlyElement vElem = elements[vertexElemIdx];
        PlyElement fElem = elements[faceElemIdx];
        if (vElem.nInstances <= 0 || vElem.nInstances > int.MaxValue ||
            fElem.nInstances <= 0 || fElem.nInstances > int.MaxValue)
            return false;

        // Validate every element can be traversed in binary mode.
        int[] elemFixedRowBytes = new int[elements.Count];
        for (int i = 0; i < elements.Count; ++i)
        {
            if (i == faceElemIdx)
                continue;
            int rb = 0;
            foreach (PlyProperty prop in elements[i].properties)
            {
                if (prop.type == PlyType.List)
                    return false;
                rb += Size(prop.type);
            }
            elemFixedRowBytes[i] = rb;
        }

        // Inspect vertex property offsets (must be Float32 for fast path).
        int xOff = -1, yOff = -1, zOff = -1;
        int nxOff = -1, nyOff = -1, nzOff = -1;
        int uOff = -1, vOff = -1, sOff = -1, tOff = -1;
        int tuOff = -1, tvOff = -1, tsOff = -1, ttOff = -1;
        int vOffCur = 0;
        foreach (PlyProperty prop in vElem.properties)
        {
            PlyType bt = BaseType(prop.type);
            switch (prop.name)
            {
                case "x": if (bt != PlyType.Float32) return false; xOff = vOffCur; break;
                case "y": if (bt != PlyType.Float32) return false; yOff = vOffCur; break;
                case "z": if (bt != PlyType.Float32) return false; zOff = vOffCur; break;
                case "nx": if (bt != PlyType.Float32) return false; nxOff = vOffCur; break;
                case "ny": if (bt != PlyType.Float32) return false; nyOff = vOffCur; break;
                case "nz": if (bt != PlyType.Float32) return false; nzOff = vOffCur; break;
                case "u": if (bt != PlyType.Float32) return false; uOff = vOffCur; break;
                case "v": if (bt != PlyType.Float32) return false; vOff = vOffCur; break;
                case "s": if (bt != PlyType.Float32) return false; sOff = vOffCur; break;
                case "t": if (bt != PlyType.Float32) return false; tOff = vOffCur; break;
                case "texture_u": if (bt != PlyType.Float32) return false; tuOff = vOffCur; break;
                case "texture_v": if (bt != PlyType.Float32) return false; tvOff = vOffCur; break;
                case "texture_s": if (bt != PlyType.Float32) return false; tsOff = vOffCur; break;
                case "texture_t": if (bt != PlyType.Float32) return false; ttOff = vOffCur; break;
            }
            vOffCur += Size(prop.type);
        }
        if (xOff < 0 || yOff < 0 || zOff < 0)
            return false;
        bool hasNormals = nxOff >= 0 && nyOff >= 0 && nzOff >= 0;
        int uv0Off = -1, uv1Off = -1;
        if (uOff >= 0 && vOff >= 0) { uv0Off = uOff; uv1Off = vOff; }
        else if (sOff >= 0 && tOff >= 0) { uv0Off = sOff; uv1Off = tOff; }
        else if (tuOff >= 0 && tvOff >= 0) { uv0Off = tuOff; uv1Off = tvOff; }
        else if (tsOff >= 0 && ttOff >= 0) { uv0Off = tsOff; uv1Off = ttOff; }
        bool hasUVs = uv0Off >= 0;

        // Inspect face properties.
        int vIdxProp = -1, fIdxProp = -1;
        bool vIdxUInt32 = false;
        for (int i = 0; i < fElem.properties.Count; ++i)
        {
            PlyProperty prop = fElem.properties[i];
            if (prop.name == "vertex_indices")
            {
                if (prop.type != PlyType.List || BaseType(prop.lengthType) != PlyType.UInt8)
                    return false;
                PlyType vt = BaseType(prop.valueType);
                if (vt != PlyType.Int32 && vt != PlyType.UInt32)
                    return false;
                vIdxProp = i;
                vIdxUInt32 = vt == PlyType.UInt32;
            }
            else if (prop.name == "face_indices")
            {
                if (prop.type == PlyType.List || BaseType(prop.type) != PlyType.Int32)
                    return false;
                fIdxProp = i;
            }
            else if (prop.type == PlyType.List)
                return false;
        }
        if (vIdxProp < 0)
            return false;

        int savedPos = pos;
        int curPos = pos, end = data.Length;
        ref byte dRef = ref MemoryMarshal.GetArrayDataReference(data);

        for (int ei = 0; ei < elements.Count; ++ei)
        {
            PlyElement elem = elements[ei];
            if (elem.nInstances == 0)
                continue;

            if (ei == vertexElemIdx)
            {
                int nVerts = (int)elem.nInstances;
                int rowBytes = elemFixedRowBytes[ei];
                long totalBytes = (long)nVerts * rowBytes;
                if (totalBytes > end - curPos)
                    goto Truncated;

                CollectionsMarshal.SetCount(p, nVerts);
                Span<Point3f> pSpan = CollectionsMarshal.AsSpan(p);
                ref Point3f pRef = ref MemoryMarshal.GetReference(pSpan);
                ref byte row = ref Unsafe.Add(ref dRef, curPos);

                if (!hasNormals && !hasUVs)
                {
#if !PBRT_FLOAT_AS_DOUBLE
                    if (rowBytes == 12 && xOff == 0 && yOff == 4 && zOff == 8 && Unsafe.SizeOf<Point3f>() == 12)
                    {
                        Unsafe.CopyBlockUnaligned(
                            ref Unsafe.As<Point3f, byte>(ref pRef), ref row, (uint)totalBytes);
                    }
                    else
#endif
                    {
                        for (int i = 0; i < nVerts; ++i)
                        {
                            float px = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, xOff));
                            float py = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, yOff));
                            float pz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, zOff));
                            Unsafe.Add(ref pRef, i) = new Point3f(px, py, pz);
                            row = ref Unsafe.Add(ref row, rowBytes);
                        }
                    }
                }
                else if (hasNormals && !hasUVs)
                {
                    CollectionsMarshal.SetCount(n, nVerts);
                    ref Normal3f nRef = ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(n));
                    for (int i = 0; i < nVerts; ++i)
                    {
                        float px = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, xOff));
                        float py = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, yOff));
                        float pz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, zOff));
                        Unsafe.Add(ref pRef, i) = new Point3f(px, py, pz);
                        float nx = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nxOff));
                        float ny = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nyOff));
                        float nz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nzOff));
                        Unsafe.Add(ref nRef, i) = new Normal3f(nx, ny, nz);
                        row = ref Unsafe.Add(ref row, rowBytes);
                    }
                }
                else if (!hasNormals)
                {
                    CollectionsMarshal.SetCount(uv, nVerts);
                    ref Point2f uvRef = ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(uv));
                    for (int i = 0; i < nVerts; ++i)
                    {
                        float px = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, xOff));
                        float py = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, yOff));
                        float pz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, zOff));
                        Unsafe.Add(ref pRef, i) = new Point3f(px, py, pz);
                        float u0 = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, uv0Off));
                        float u1 = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, uv1Off));
                        Unsafe.Add(ref uvRef, i) = new Point2f(u0, u1);
                        row = ref Unsafe.Add(ref row, rowBytes);
                    }
                }
                else
                {
                    CollectionsMarshal.SetCount(n, nVerts);
                    ref Normal3f nRef = ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(n));
                    CollectionsMarshal.SetCount(uv, nVerts);
                    ref Point2f uvRef = ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(uv));
                    for (int i = 0; i < nVerts; ++i)
                    {
                        float px = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, xOff));
                        float py = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, yOff));
                        float pz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, zOff));
                        Unsafe.Add(ref pRef, i) = new Point3f(px, py, pz);
                        float nx = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nxOff));
                        float ny = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nyOff));
                        float nz = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, nzOff));
                        Unsafe.Add(ref nRef, i) = new Normal3f(nx, ny, nz);
                        float u0 = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, uv0Off));
                        float u1 = Unsafe.ReadUnaligned<float>(ref Unsafe.Add(ref row, uv1Off));
                        Unsafe.Add(ref uvRef, i) = new Point2f(u0, u1);
                        row = ref Unsafe.Add(ref row, rowBytes);
                    }
                }
                curPos += (int)totalBytes;
            }
            else if (ei == faceElemIdx)
            {
                int nFaces = (int)elem.nInstances;
                int nFaceProps = elem.properties.Count;
                bool simpleFace = nFaceProps == 1 || (nFaceProps == 2 && vIdxProp == 0 && fIdxProp == 1);
                if (simpleFace)
                {
                    bool readFI = fIdxProp == 1;
                    int minFaceBytes = readFI ? 5 : 1;
                    if ((long)nFaces * minFaceBytes > end - curPos)
                        goto Truncated;

                    // Each triangle face consumes 13 bytes (17 with face_indices), so bounding by
                    // remaining bytes prevents oversized allocation on corrupt/truncated headers.
                    int triFaceStride = readFI ? 17 : 13;
                    int maxTriFaces = Math.Min(nFaces, (end - curPos) / triFaceStride);
                    int triBase = triIndices.Count;
                    CollectionsMarshal.SetCount(triIndices, triBase + maxTriFaces * 3);
                    ref int triDst = ref Unsafe.Add(ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(triIndices)), triBase);
                    int triCount = 0;

                    if (!readFI)
                    {
                        for (int f = 0; f < nFaces; ++f)
                        {
                            if (curPos + 13 <= end && Unsafe.Add(ref dRef, curPos) == 3)
                            {
                                Unsafe.CopyBlockUnaligned(
                                    ref Unsafe.As<int, byte>(ref Unsafe.Add(ref triDst, triCount)),
                                    ref Unsafe.Add(ref dRef, curPos + 1), 12);
                                triCount += 3;
                                curPos += 13;
                                continue;
                            }
                            if (curPos >= end)
                                goto Truncated;
                            int len = Unsafe.Add(ref dRef, curPos++);
                            int bytesNeeded = len * 4;
                            if (bytesNeeded > end - curPos)
                                goto Truncated;
                            if (len == 4)
                            {
                                int i0 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos));
                                int i1 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 4));
                                int i2 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 8));
                                int i3 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 12));
                                // Bilinear patch vertex order: 0, 1, 3, 2.
                                quadIndices.Add(i0);
                                quadIndices.Add(i1);
                                quadIndices.Add(i3);
                                quadIndices.Add(i2);
                            }
                            else
                            {
                                onWarning?.Invoke($"plymesh: Ignoring face with {len} vertices (only triangles and quads are supported!)");
                            }
                            curPos += bytesNeeded;
                        }
                        CollectionsMarshal.SetCount(triIndices, triBase + triCount);
                    }
                    else
                    {
                        int triFiBase = triFaceIndices.Count;
                        CollectionsMarshal.SetCount(triFaceIndices, triFiBase + maxTriFaces);
                        ref int triFiDst = ref Unsafe.Add(ref MemoryMarshal.GetReference(CollectionsMarshal.AsSpan(triFaceIndices)), triFiBase);
                        int triFiCount = 0;
                        for (int f = 0; f < nFaces; ++f)
                        {
                            if (curPos + 17 <= end && Unsafe.Add(ref dRef, curPos) == 3)
                            {
                                Unsafe.CopyBlockUnaligned(
                                    ref Unsafe.As<int, byte>(ref Unsafe.Add(ref triDst, triCount)),
                                    ref Unsafe.Add(ref dRef, curPos + 1), 12);
                                triCount += 3;
                                Unsafe.Add(ref triFiDst, triFiCount++) = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 13));
                                curPos += 17;
                                continue;
                            }
                            if (curPos >= end)
                                goto Truncated;
                            int len = Unsafe.Add(ref dRef, curPos++);
                            int bytesNeeded = len * 4 + 4;
                            if (bytesNeeded > end - curPos)
                                goto Truncated;
                            int faceIdx = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + len * 4));
                            if (len == 4)
                            {
                                int i0 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos));
                                int i1 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 4));
                                int i2 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 8));
                                int i3 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 12));
                                // Bilinear patch vertex order: 0, 1, 3, 2.
                                quadIndices.Add(i0);
                                quadIndices.Add(i1);
                                quadIndices.Add(i3);
                                quadIndices.Add(i2);
                                quadFaceIndices.Add(faceIdx);
                            }
                            else
                            {
                                onWarning?.Invoke($"plymesh: Ignoring face with {len} vertices (only triangles and quads are supported!)");
                            }
                            curPos += bytesNeeded;
                        }
                        CollectionsMarshal.SetCount(triIndices, triBase + triCount);
                        CollectionsMarshal.SetCount(triFaceIndices, triFiBase + triFiCount);
                    }
                }
                else
                {
                    int maxTriEst = Math.Min(nFaces, (end - curPos) / 13);
                    triIndices.EnsureCapacity(triIndices.Count + maxTriEst * 3);
                    if (fIdxProp >= 0)
                        triFaceIndices.EnsureCapacity(triFaceIndices.Count + maxTriEst);

                    int[] propSizes = new int[nFaceProps];
                    for (int k = 0; k < nFaceProps; ++k)
                        propSizes[k] = k == vIdxProp ? 0 : Size(elem.properties[k].type);

                    for (int f = 0; f < nFaces; ++f)
                    {
                        int faceLen = 0;
                        int faceIdx = 0;
                        for (int k = 0; k < nFaceProps; ++k)
                        {
                            if (k == vIdxProp)
                            {
                                if (curPos >= end)
                                    goto Truncated;
                                int len = Unsafe.Add(ref dRef, curPos++);
                                if (len * 4 > end - curPos)
                                    goto Truncated;
                                faceLen = len;
                                if (len == 3)
                                {
                                    triIndices.Add(Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos)));
                                    triIndices.Add(Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 4)));
                                    triIndices.Add(Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 8)));
                                }
                                else if (len == 4)
                                {
                                    int i0 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos));
                                    int i1 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 4));
                                    int i2 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 8));
                                    int i3 = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos + 12));
                                    quadIndices.Add(i0);
                                    quadIndices.Add(i1);
                                    quadIndices.Add(i3);
                                    quadIndices.Add(i2);
                                }
                                else
                                {
                                    onWarning?.Invoke($"plymesh: Ignoring face with {len} vertices (only triangles and quads are supported!)");
                                }
                                curPos += len * 4;
                            }
                            else if (k == fIdxProp)
                            {
                                if (curPos + 4 > end)
                                    goto Truncated;
                                faceIdx = Unsafe.ReadUnaligned<int>(ref Unsafe.Add(ref dRef, curPos));
                                curPos += 4;
                            }
                            else
                            {
                                int sz = propSizes[k];
                                if (curPos + sz > end)
                                    goto Truncated;
                                curPos += sz;
                            }
                        }
                        if (fIdxProp >= 0)
                        {
                            if (faceLen == 3)
                                triFaceIndices.Add(faceIdx);
                            else if (faceLen == 4)
                                quadFaceIndices.Add(faceIdx);
                        }
                    }
                }
                _ = vIdxUInt32;
            }
            else
            {
                long skipBytes = elem.nInstances * elemFixedRowBytes[ei];
                if (skipBytes > end - curPos)
                    goto Truncated;
                curPos += (int)skipBytes;
            }
        }

        pos = curPos;
        return true;

    Truncated:
        p.Clear();
        n.Clear();
        uv.Clear();
        triFaceIndices.Clear();
        quadFaceIndices.Clear();
        triIndices.Clear();
        quadIndices.Clear();
        pos = savedPos;
        return false;
    }

    private bool ReadPropertySpec(PlyElement element, in PropSpec spec, PlyArgument argument, bool isAscii)
    {
        Func<PlyArgument, bool>? readCb = spec.cb;
        if (!spec.isList)
        {
            argument.length = 1;
            argument.valueIndex = 0;
            if (!isAscii && readCb == null)
            {
                if (pos + spec.size > data.Length)
                {
                    errorCb($"Error reading '{spec.prop.name}' of '{element.name}' number {argument.instanceIndex}");
                    return false;
                }
                pos += spec.size;
                return true;
            }
            if (!ReadBaseValue(spec.baseType, spec.size, isAscii, out argument.value))
            {
                errorCb($"Error reading '{spec.prop.name}' of '{element.name}' number {argument.instanceIndex}");
                return false;
            }
            if (readCb != null && !readCb(argument))
            {
                errorCb("Aborted by user");
                return false;
            }
            return true;
        }

        // Get list length
        if (!ReadBaseValue(spec.lenBaseType, spec.lenSize, isAscii, out double length))
        {
            errorCb($"Error reading '{spec.prop.name}' of '{element.name}' number {argument.instanceIndex}");
            return false;
        }
        // Invoke callback to pass length in value field
        long len = (long)length;
        argument.length = len;
        argument.valueIndex = -1;
        argument.value = length;
        if (readCb != null && !readCb(argument))
        {
            errorCb("Aborted by user");
            return false;
        }
        // Fast skip if no callback in binary mode
        if (!isAscii && readCb == null && len >= 0)
        {
            long skip = len * spec.valSize;
            if (skip <= data.Length - pos)
            {
                pos += (int)skip;
                return true;
            }
        }
        // For each value in list
        for (long l = 0; l < len; l++)
        {
            // Read value from file
            argument.valueIndex = l;
            if (!ReadBaseValue(spec.valBaseType, spec.valSize, isAscii, out argument.value))
            {
                errorCb($"Error reading value number {l + 1} of '{spec.prop.name}' of " +
                        $"'{element.name}' number {argument.instanceIndex}");
                return false;
            }
            // Invoke callback to pass value
            if (readCb != null && !readCb(argument))
            {
                errorCb("Aborted by user");
                return false;
            }
        }
        return true;
    }

    // Like RPly's types: char/uchar/short/... are aliases of int8/uint8/...
    private static PlyType BaseType(PlyType t) => t >= PlyType.Char && t < PlyType.List ? (PlyType)(t - PlyType.Char) : t;

    private static int Size(PlyType t) => BaseType(t) switch
    {
        PlyType.Int8 or PlyType.UInt8 => 1,
        PlyType.Int16 or PlyType.UInt16 => 2,
        PlyType.Int32 or PlyType.UInt32 or PlyType.Float32 => 4,
        _ => 8
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static double ReadBinaryLEValue(PlyType baseType, ref byte src) => baseType switch
    {
        PlyType.Int8 => (sbyte)src,
        PlyType.UInt8 => src,
        PlyType.Int16 => Unsafe.ReadUnaligned<short>(ref src),
        PlyType.UInt16 => Unsafe.ReadUnaligned<ushort>(ref src),
        PlyType.Int32 => Unsafe.ReadUnaligned<int>(ref src),
        PlyType.UInt32 => Unsafe.ReadUnaligned<uint>(ref src),
        PlyType.Float32 => Unsafe.ReadUnaligned<float>(ref src),
        _ => Unsafe.ReadUnaligned<double>(ref src)
    };

    private bool ReadWordSpan(out ReadOnlySpan<byte> word)
    {
        byte[] d = data;
        int p = pos, len = d.Length;
        while (p < len && IsBlank(d[p]))
            ++p;
        if (p >= len)
        {
            pos = p;
            errorCb("Unexpected end of file");
            word = default;
            return false;
        }
        int start = p;
        while (p < len && !IsBlank(d[p]))
            ++p;
        word = d.AsSpan(start, p - start);
        if (p < len)
            ++p;
        pos = p;
        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool TryParseAsciiInt(ReadOnlySpan<byte> word, out long value)
    {
        int len = word.Length;
        if (len > 0 && len <= 18)
        {
            int i = 0;
            bool neg = false;
            byte b0 = word[0];
            if (b0 == (byte)'-')
            {
                neg = true;
                i = 1;
            }
            else if (b0 == (byte)'+')
                i = 1;
            if (i < len)
            {
                long acc = 0;
                bool ok = true;
                for (; i < len; ++i)
                {
                    uint d = (uint)(word[i] - (byte)'0');
                    if (d > 9u)
                    {
                        ok = false;
                        break;
                    }
                    acc = acc * 10 + d;
                }
                if (ok)
                {
                    value = neg ? -acc : acc;
                    return true;
                }
            }
        }
        return long.TryParse(word, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out value);
    }

    private bool ReadBaseValue(PlyType baseType, int size, bool isAscii, out double value)
    {
        value = 0;
        if (isAscii)
        {
            if (!ReadWordSpan(out ReadOnlySpan<byte> word))
                return false;
            if (baseType == PlyType.Float32 || baseType == PlyType.Float64)
            {
                // strtod() directly on ASCII/UTF-8 bytes (zero string allocation)
                if (!double.TryParse(word, NumberStyles.Float, CultureInfo.InvariantCulture, out value))
                    return false;
                double max = baseType == PlyType.Float32 ? float.MaxValue : double.MaxValue;
                return !(value < -max || value > max);
            }
            // strtol() directly on ASCII bytes
            if (!TryParseAsciiInt(word, out long l))
                return false;
            value = l;
            return baseType switch
            {
                PlyType.Int8 => l >= sbyte.MinValue && l <= sbyte.MaxValue,
                PlyType.UInt8 => l >= 0 && l <= byte.MaxValue,
                PlyType.Int16 => l >= short.MinValue && l <= short.MaxValue,
                PlyType.UInt16 => l >= 0 && l <= ushort.MaxValue,
                PlyType.Int32 => l >= int.MinValue && l <= int.MaxValue,
                _ => l >= 0 && l <= uint.MaxValue
            };
        }

        if (pos + size > data.Length)
            return false;
        if (storageMode == PlyStorageMode.LittleEndian && BitConverter.IsLittleEndian)
        {
            value = ReadBinaryLEValue(baseType, ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(data), pos));
            pos += size;
            return true;
        }
        ReadOnlySpan<byte> b = data.AsSpan(pos, size);
        pos += size;
        bool big = storageMode == PlyStorageMode.BigEndian;
        value = baseType switch
        {
            PlyType.Int8 => (sbyte)b[0],
            PlyType.UInt8 => b[0],
            PlyType.Int16 => big ? BinaryPrimitives.ReadInt16BigEndian(b) : BinaryPrimitives.ReadInt16LittleEndian(b),
            PlyType.UInt16 => big ? BinaryPrimitives.ReadUInt16BigEndian(b) : BinaryPrimitives.ReadUInt16LittleEndian(b),
            PlyType.Int32 => big ? BinaryPrimitives.ReadInt32BigEndian(b) : BinaryPrimitives.ReadInt32LittleEndian(b),
            PlyType.UInt32 => big ? BinaryPrimitives.ReadUInt32BigEndian(b) : BinaryPrimitives.ReadUInt32LittleEndian(b),
            PlyType.Float32 => big ? BinaryPrimitives.ReadSingleBigEndian(b) : BinaryPrimitives.ReadSingleLittleEndian(b),
            _ => big ? BinaryPrimitives.ReadDoubleBigEndian(b) : BinaryPrimitives.ReadDoubleLittleEndian(b)
        };
        return true;
    }

    // ---- Writing ----

    public static PlyFile? Create(string name, PlyStorageMode storageMode, Action<string>? errorCb)
    {
        errorCb ??= DefaultErrorCb;
        FileStream fs;
        try
        {
            fs = File.Create(name);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            errorCb("Unable to create file");
            return null;
        }
        if (storageMode == PlyStorageMode.Default)
            storageMode = BitConverter.IsLittleEndian ? PlyStorageMode.LittleEndian : PlyStorageMode.BigEndian;
        return new PlyFile(errorCb, new BufferedStream(fs, 1 << 16), storageMode);
    }

    public void AddElement(string name, long nInstances) => elements.Add(new PlyElement(name, nInstances));

    public void AddScalarProperty(string name, PlyType type)
    {
        CHECK(type < PlyType.List);
        elements[^1].properties.Add(new PlyProperty(name) { type = type });
    }

    public void AddListProperty(string name, PlyType lengthType, PlyType valueType)
    {
        CHECK(lengthType < PlyType.List && valueType < PlyType.List);
        elements[^1].properties.Add(new PlyProperty(name)
        {
            type = PlyType.List, lengthType = lengthType, valueType = valueType
        });
    }

    public void AddComment(string comment) => comments.Add(comment);
    public void AddObjInfo(string objInfo) => objInfos.Add(objInfo);

    private void WriteString(string s) => output!.Write(Encoding.Latin1.GetBytes(s));

    public bool WriteHeader()
    {
        StringBuilder sb = new();
        sb.Append($"ply\nformat {storageModeNames[(int)storageMode]} 1.0\n");
        foreach (string c in comments)
            sb.Append($"comment {c}\n");
        foreach (string o in objInfos)
            sb.Append($"obj_info {o}\n");
        foreach (PlyElement element in elements)
        {
            sb.Append(CultureInfo.InvariantCulture, $"element {element.name} {element.nInstances}\n");
            foreach (PlyProperty property in element.properties)
            {
                if (property.type == PlyType.List)
                    sb.Append($"property list {typeNames[(int)property.lengthType]} " +
                              $"{typeNames[(int)property.valueType]} {property.name}\n");
                else
                    sb.Append($"property {typeNames[(int)property.type]} {property.name}\n");
            }
        }
        sb.Append("end_header\n");
        WriteString(sb.ToString());
        // (Skip leading elements without instances, as RPly's writes do
        // after each element.)
        while (wElement < elements.Count && elements[wElement].nInstances == 0)
            ++wElement;
        return true;
    }

    public bool Write(double value)
    {
        if (wElement >= elements.Count)
            return false;
        PlyElement element = elements[wElement];
        if (wProperty >= element.properties.Count)
            return false;
        PlyProperty property = element.properties[wProperty];
        PlyType type;
        if (property.type == PlyType.List)
        {
            if (wValueIndex == 0)
            {
                type = property.lengthType;
                wLength = (long)value;
            }
            else
                type = property.valueType;
        }
        else
        {
            type = property.type;
            wLength = 0;
        }
        if (!WriteValue(type, value))
        {
            errorCb($"Failed writing {property.name} of {element.name} {wInstanceIndex} " +
                    $"({(storageMode == PlyStorageMode.Ascii ? "ascii" : "binary")}: {typeNames[(int)type]})");
            return false;
        }
        bool breakAfter = false, spaceAfter = true;
        wValueIndex++;
        if (wValueIndex > wLength)
        {
            wValueIndex = 0;
            wProperty++;
        }
        if (wProperty >= element.properties.Count)
        {
            wProperty = 0;
            wInstanceIndex++;
            breakAfter = true;
            spaceAfter = false;
        }
        if (wInstanceIndex >= element.nInstances)
        {
            wInstanceIndex = 0;
            do
                wElement++;
            while (wElement < elements.Count && elements[wElement].nInstances == 0);
        }
        if (storageMode == PlyStorageMode.Ascii)
        {
            if (spaceAfter)
                output!.WriteByte((byte)' ');
            if (breakAfter)
                output!.WriteByte((byte)'\n');
        }
        return true;
    }

    private bool WriteValue(PlyType type, double value)
    {
        type = BaseType(type);
        (double min, double max) = type switch
        {
            PlyType.Int8 => ((double)sbyte.MinValue, (double)sbyte.MaxValue),
            PlyType.UInt8 => (0, byte.MaxValue),
            PlyType.Int16 => (short.MinValue, short.MaxValue),
            PlyType.UInt16 => (0, ushort.MaxValue),
            PlyType.Int32 => (int.MinValue, int.MaxValue),
            PlyType.UInt32 => (0, uint.MaxValue),
            PlyType.Float32 => (-float.MaxValue, float.MaxValue),
            _ => (-double.MaxValue, double.MaxValue)
        };
        if (value > max || value < min)
            return false;

        if (storageMode == PlyStorageMode.Ascii)
        {
            WriteString(type switch
            {
                PlyType.Float32 => FormatG((float)value),
                PlyType.Float64 => FormatG(value),
                // (RPly prints uint32 with %d.)
                PlyType.UInt32 => ((int)(uint)value).ToString(CultureInfo.InvariantCulture),
                _ => ((long)value).ToString(CultureInfo.InvariantCulture)
            });
            return true;
        }

        Span<byte> b = stackalloc byte[Size(type)];
        bool big = storageMode == PlyStorageMode.BigEndian;
        switch (type)
        {
            case PlyType.Int8: b[0] = (byte)(sbyte)value; break;
            case PlyType.UInt8: b[0] = (byte)value; break;
            case PlyType.Int16:
                if (big) BinaryPrimitives.WriteInt16BigEndian(b, (short)value); else BinaryPrimitives.WriteInt16LittleEndian(b, (short)value);
                break;
            case PlyType.UInt16:
                if (big) BinaryPrimitives.WriteUInt16BigEndian(b, (ushort)value); else BinaryPrimitives.WriteUInt16LittleEndian(b, (ushort)value);
                break;
            case PlyType.Int32:
                if (big) BinaryPrimitives.WriteInt32BigEndian(b, (int)value); else BinaryPrimitives.WriteInt32LittleEndian(b, (int)value);
                break;
            case PlyType.UInt32:
                if (big) BinaryPrimitives.WriteUInt32BigEndian(b, (uint)value); else BinaryPrimitives.WriteUInt32LittleEndian(b, (uint)value);
                break;
            case PlyType.Float32:
                if (big) BinaryPrimitives.WriteSingleBigEndian(b, (float)value); else BinaryPrimitives.WriteSingleLittleEndian(b, (float)value);
                break;
            default:
                if (big) BinaryPrimitives.WriteDoubleBigEndian(b, value); else BinaryPrimitives.WriteDoubleLittleEndian(b, value);
                break;
        }
        output!.Write(b);
        return true;
    }

    // printf("%g")
    private static string FormatG(double v)
    {
        if (v == 0)
            return double.IsNegative(v) ? "-0" : "0";
        if (double.IsNaN(v))
            return "nan";
        if (double.IsInfinity(v))
            return v < 0 ? "-inf" : "inf";
        // %g uses 6 significant digits and %e style for exponents < -4 or
        // >= 6, with trailing zeros removed.
        string e = v.ToString("E5", CultureInfo.InvariantCulture);
        int exp = int.Parse(e.AsSpan(e.IndexOf('E') + 1), CultureInfo.InvariantCulture);
        if (exp < -4 || exp >= 6)
        {
            string mant = e[..e.IndexOf('E')];
            if (mant.Contains('.'))
                mant = mant.TrimEnd('0').TrimEnd('.');
            return $"{mant}e{(exp < 0 ? '-' : '+')}{Math.Abs(exp):00}";
        }
        string f = v.ToString("F" + Math.Max(0, 5 - exp), CultureInfo.InvariantCulture);
        if (f.Contains('.'))
            f = f.TrimEnd('0').TrimEnd('.');
        return f;
    }

    public bool Close()
    {
        if (output != null)
        {
            try
            {
                output.Dispose();
            }
            catch (IOException)
            {
                errorCb("Error closing up");
                return false;
            }
        }
        return true;
    }
}
