// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/file.h and file.cpp
//
// File contents are byte arrays (pbrt uses std::string). FOpenRead() and
// FOpenWrite() aren't needed; .NET's file APIs handle UTF-8/UTF-16 names.

using System.Buffers.Binary;
using System.Globalization;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;

namespace Pbrt;

public static partial class Util
{
    private static string searchDirectory = "";

    // File.OpenRead, File.Exists and Path.GetFullPath remove ".." before
    // making a system call. On Unix it refers to the parent of the resolved
    // directory, which may be the target of a symbolic link.
    [LibraryImport("libc", EntryPoint = "realpath", StringMarshalling = StringMarshalling.Utf8,
                   SetLastError = true)]
    private static partial nint RealPath(string path, nint buffer);

    private static unsafe string? UnixPath(string path)
    {
        if (path.Length == 0 || path.Contains('\0'))
            return null;
        nint result = RealPath(path, 0);
        if (result == 0)
            return null;
        try
        {
            return Marshal.PtrToStringUTF8(result);
        }
        finally
        {
            NativeMemory.Free((void*)result);
        }
    }

    // Also handle a top-level scene and the current-directory fallback.
    // Never let .NET erase an inaccessible or missing parent component.
    internal static string InputPath(string filename)
    {
        if (OperatingSystem.IsWindows() || !filename.Contains("..", StringComparison.Ordinal))
            return filename;
        return UnixPath(filename) ?? throw new IOException($"{filename}: {Marshal.GetLastPInvokeErrorMessage()}");
    }

    private static string? FullInputPath(string filename) =>
        filename.Length == 0 ? null : OperatingSystem.IsWindows() ? Path.GetFullPath(filename) : UnixPath(filename);

    // File and Filename Function Definitions
    public static void SetSearchDirectory(string filename)
    {
        string path = filename;
        if (!Directory.Exists(OperatingSystem.IsWindows() ? path : UnixPath(path)))
            path = Path.GetDirectoryName(path) ?? "";
        searchDirectory = path;
    }

    private static bool IsAbsolutePath(string filename)
    {
        if (filename.Length == 0)
            return false;
        return Path.IsPathRooted(filename);
    }

    public static string ResolveFilename(string filename)
    {
        if (searchDirectory.Length == 0 || filename.Length == 0 || IsAbsolutePath(filename))
            return filename;

        string filepath = Path.Combine(searchDirectory, filename);
        if (!OperatingSystem.IsWindows())
            return UnixPath(filepath) ?? filename;
        if (File.Exists(filepath) || Directory.Exists(filepath))
            return Path.GetFullPath(filepath);
        return filename;
    }

    public static List<string> MatchingFilenames(string filenameBase)
    {
        List<string> filenames = [];

        string dirStr = Path.GetDirectoryName(filenameBase) ?? "";
        string baseName = Path.GetFileName(filenameBase);
        if (dirStr.Length == 0)
            dirStr = ".";
        if (!Directory.Exists(dirStr))
            ErrorExit($"{Path.GetDirectoryName(filenameBase)}: unable to open directory\n");

        foreach (string path in Directory.EnumerateFiles(dirStr))
        {
            string name = Path.GetFileName(path);
            if (name.StartsWith(baseName, StringComparison.Ordinal))
                filenames.Add(Path.Combine(Path.GetDirectoryName(filenameBase) ?? "", name));
        }

        return filenames;
    }

    public static bool FileExists(string filename) =>
        File.Exists(OperatingSystem.IsWindows() ? filename : UnixPath(filename));

    public static bool HasExtension(string filename, string e)
    {
        string ext = e;
        if (ext.Length != 0 && ext[0] == '.')
            ext = ext[1..];

        string filenameExtension = Path.GetExtension(filename);
        if (filenameExtension.StartsWith('.'))
            filenameExtension = filenameExtension[1..];
        if (ext.Length > filenameExtension.Length)
            return false;
        return filenameExtension.EndsWith(ext, StringComparison.OrdinalIgnoreCase);
    }

    public static string RemoveExtension(string filename)
    {
        string ext = Path.GetExtension(filename);
        if (ext.Length <= 1)
            return filename;
        return filename[..^ext.Length];
    }

    // pbrt returns the contents as a std::string; here they are bytes.
    public static byte[] ReadFileContents(string filename)
    {
        try
        {
            return File.ReadAllBytes(InputPath(filename));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ErrorExit($"{filename}: {ErrorString(e)}");
            return [];
        }
    }

    // GZipStream checks CRC and ISIZE independently for every member.
    // The final ISIZE is only the last member's size modulo 2^32, never
    // the total size of a concatenated stream.
    internal static GZipStream OpenGzip(string filename, out uint size)
    {
        FileStream file = File.OpenRead(InputPath(filename));
        try
        {
            if (file.Length < 18)
                throw new InvalidDataException("Truncated gzip file");
            Span<byte> trailer = stackalloc byte[4];
            file.Position = file.Length - 4;
            file.ReadExactly(trailer);
            size = BinaryPrimitives.ReadUInt32LittleEndian(trailer);
            if (size > file.Length * 1032L + 65536L)
                throw new InvalidDataException("Invalid gzip size");
            file.Position = 0;
            return new GZipStream(file, CompressionMode.Decompress);
        }
        catch
        {
            file.Dispose();
            throw;
        }
    }

    // A malformed next header can terminate GZipStream successfully. On
    // seekable input the runtime leaves those unconsumed bytes in the file.
    internal static void CheckGzipEnd(GZipStream gzip)
    {
        Stream file = gzip.BaseStream;
        if (file.Position != file.Length)
            throw new InvalidDataException("Invalid data after gzip member");
    }

    public static byte[] ReadDecompressedFileContents(string filename)
    {
        try
        {
            using GZipStream gz = OpenGzip(filename, out uint size);
            if (size > Array.MaxLength)
                throw new InvalidDataException("Gzip output too large for a byte array");
            byte[] result = GC.AllocateUninitializedArray<byte>((int)size);
            gz.ReadExactly(result);
            int extra = gz.ReadByte();
            if (extra < 0)
            {
                CheckGzipEnd(gz);
                return result;
            }
            using MemoryStream combined = new();
            combined.Write(result);
            combined.WriteByte((byte)extra);
            gz.CopyTo(combined);
            CheckGzipEnd(gz);
            return combined.ToArray();
        }
        catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            ErrorExit($"{filename}: invalid or unreadable compressed data: {e.Message}");
            return [];
        }
    }

    public static bool WriteFileContents(string filename, string contents) =>
        WriteFileContents(filename, Encoding.UTF8.GetBytes(contents));

    public static bool WriteFileContents(string filename, ReadOnlySpan<byte> contents)
    {
        if (TryWriteFileContents(filename, contents, out string error))
            return true;
        Error($"{filename}: {error}");
        return false;
    }

    internal static bool TryWriteFileContents(string filename, ReadOnlySpan<byte> contents, out string error)
    {
        try
        {
            using FileStream f = File.Create(filename);
            f.Write(contents);
            error = "";
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException
                                  or ArgumentException or NotSupportedException)
        {
            // File.Create maps opening a directory to UnauthorizedAccessException
            // on several platforms. Keep the path error distinct from permissions.
            error = e is UnauthorizedAccessException && Directory.Exists(filename)
                ? "Is a directory" : e.Message;
            return false;
        }
    }

    public static bool RemoveFile(string filename)
    {
        try
        {
            if (!File.Exists(filename))
                return false;
            File.Delete(filename);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static bool TryParseFloatFileNumber(ReadOnlySpan<byte> s, out Float v)
    {
        if (Float.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out v))
        {
            if (Float.IsInfinity(v) || Float.IsSubnormal(v))
                return false;
            if (v == 0)
            {
                // Reject underflow to zero from nonzero mantissa digits (matching Atof/std::stof).
                for (int i = 0; i < s.Length; ++i)
                {
                    byte b = s[i];
                    if (b == (byte)'e' || b == (byte)'E')
                        break;
                    if (b >= (byte)'1' && b <= (byte)'9')
                        return false;
                }
            }
            return true;
        }
        // Fallback for non-standard tokens (e.g. "0.0.0") that Atof parses by longest numeric prefix.
        return Atof(Encoding.ASCII.GetString(s), out v);
    }

    public static List<Float> ReadFloatFile(string filename)
    {
        byte[] contents;
        try
        {
            contents = File.ReadAllBytes(InputPath(filename));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Error($"{filename}: unable to open file");
            return [];
        }

        bool inNumber = false;
        int numStart = 0, numLen = 0;
        int lineNumber = 1;
        var values = new List<Float>();
        for (int pos = 0; pos < contents.Length; ++pos)
        {
            byte b = contents[pos];
            if (b == (byte)'\n')
                ++lineNumber;
            if (inNumber)
            {
                if (numLen >= 32)
                    LOG_FATAL($"Overflowed buffer for parsing number in file: {filename} at line {lineNumber}");
                // Note: this is not very robust, and would accept something
                // like 0.0.0.0eeee-+--2 as a valid number.
                if ((uint)(b - (byte)'0') <= 9u || b == (byte)'.' || b == (byte)'e' || b == (byte)'E' ||
                    b == (byte)'-' || b == (byte)'+')
                {
                    ++numLen;
                }
                else
                {
                    ReadOnlySpan<byte> numSpan = contents.AsSpan(numStart, numLen);
                    if (!TryParseFloatFileNumber(numSpan, out Float v))
                        ErrorExit($"{filename}: unable to parse float value \"{Encoding.ASCII.GetString(numSpan)}\"");
                    values.Add(v);
                    inNumber = false;
                    numLen = 0;
                }
            }
            else
            {
                if ((uint)(b - (byte)'0') <= 9u || b == (byte)'.' || b == (byte)'-' || b == (byte)'+')
                {
                    inNumber = true;
                    numStart = pos;
                    numLen = 1;
                }
                else if (b == (byte)'#')
                {
                    while (++pos < contents.Length && contents[pos] != (byte)'\n')
                        ;
                    ++lineNumber;
                }
                else if (!(b == (byte)' ' || (b >= (byte)'\t' && b <= (byte)'\r'))) // !isspace(c)
                {
                    Error($"{filename}: unexpected character \"{(char)b}\" found at line {lineNumber}.");
                    return [];
                }
            }
        }
        return values;
    }
}
