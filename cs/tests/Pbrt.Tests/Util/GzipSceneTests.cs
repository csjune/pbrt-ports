// SPDX-License-Identifier: Apache-2.0

using System.IO.Compression;
using System.Text;

namespace Pbrt.Tests;

public class GzipSceneTests
{
    private static byte[] Encode(params string[] members)
    {
        using MemoryStream output = new();
        foreach (string member in members)
        {
            using GZipStream gzip = new(output, CompressionLevel.Fastest, leaveOpen: true);
            gzip.Write(Encoding.UTF8.GetBytes(member));
        }
        return output.ToArray();
    }

    [Fact]
    public void SceneKeywordCanCrossEqualAndEmptyMembers()
    {
        string path = ImageTests.InTestDir("split-keyword.pbrt.gz");
        try
        {
            foreach (byte[] data in new[] { Encode("World", "Begin"), Encode("", "World", "", "Begin", "") })
            {
                File.WriteAllBytes(path, data);
                Assert.Equal("WorldBegin"u8.ToArray(), ReadDecompressedFileContents(path));
                using Tokenizer? tokens = Tokenizer.CreateFromFile(path, (msg, _) => Assert.Fail(msg));
                Assert.NotNull(tokens);
                Assert.Equal("WorldBegin", tokens.Next()?.token);
                Assert.Null(tokens.Next());
            }
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData("crc")]
    [InlineData("size")]
    [InlineData("header")]
    [InlineData("truncated")]
    public void BadLaterMemberDoesNotYieldAPartialScene(string error)
    {
        string path = ImageTests.InTestDir($"bad-trailer-{error}.pbrt.gz");
        try
        {
            // The valid member is large enough for the tokenizer to refill.
            byte[] first = Encode("WorldBegin\n#" + new string(' ', 80000) + "\n");
            byte[] bytes = [.. first, .. Encode("Shape \"sphere\"\n")];
            if (error == "truncated")
                bytes = bytes[..^8];
            else if (error == "header")
                bytes[first.Length] ^= 1;
            else
                bytes[^(error == "crc" ? 8 : 4)] ^= 1;
            File.WriteAllBytes(path, bytes);
            List<string> errors = [];
            using (Tokenizer? tokens = Tokenizer.CreateFromFile(path, (msg, _) => errors.Add(msg)))
                while (tokens?.Next() != null) { }
            Assert.Contains(path, Assert.Single(errors));
            Assert.Throws<FatalErrorException>(() => ReadDecompressedFileContents(path));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void PlyHeaderCanCrossMembersAndChecksTheLastCrc()
    {
        string path = ImageTests.InTestDir("split-header.ply.gz");
        try
        {
            byte[] bytes = Encode("ply\nformat asc", "", "ii 1.0\nelement vertex 1\nproperty float x\nend_header\n3\n");
            File.WriteAllBytes(path, bytes);
            List<string> errors = [];
            PlyFile? ply = PlyFile.Open(path, errors.Add);
            Assert.NotNull(ply);
            Assert.True(ply.ReadHeader());
            Assert.Empty(errors);
            bytes[^8] ^= 1;
            File.WriteAllBytes(path, bytes);
            Assert.Null(PlyFile.Open(path, errors.Add));
            Assert.Single(errors);
        }
        finally
        {
            File.Delete(path);
        }
    }
}
