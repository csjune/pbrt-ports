// SPDX-License-Identifier: Apache-2.0
using System.Diagnostics;
using System.Security.Cryptography;

namespace Pbrt.Tests;

public class Rgb2SpecOptTests
{
    // The C++ CPU fitter's 16^3 results, decoded by fitted_table_digest in
    // tools/test_parity.py. Hash the resolution, scale and all coefficients
    // in the shared little-endian binary format, including signs of zero.
    [Theory]
    [InlineData("sRGB", "9F399D45E13F19E9B81C4AC3EFC1F13AD8EEE3F433590E0D17C99D8CAA61C0A1")]
    [InlineData("DCI_P3", "F41A58B0AC827D8BC2FE4C6DD053A5681B52974DEEEBB8490A28EF6BA09CB98D")]
    [InlineData("REC2020", "0838E441903A87A3C670C72EDDD5EF88C278044057B847D4D25B0933B9A18B3C")]
    [InlineData("ACES2065_1", "0EDCA4089954FD359A86A667F77B46A18C47AE31198403B32315804D365420A2")]
    public async Task CpuTable(string gamut, string expected)
    {
        DirectoryInfo dir = Directory.CreateTempSubdirectory("pbrt-rgb-fit");
        try
        {
            string dll = Path.Combine(AppContext.BaseDirectory, "Pbrt.Rgb2SpecOpt.dll");
            string path = Path.Combine(dir.FullName, "table.bin");
            ProcessStartInfo start = new("dotnet")
            {
                ArgumentList = { dll, "16", path, gamut },
                WorkingDirectory = dir.FullName,
                UseShellExecute = false
            };
            using Process process = Process.Start(start)!;
            await process.WaitForExitAsync();
            Assert.Equal(0, process.ExitCode);
            Assert.Equal(expected, Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))));
        }
        finally
        {
            dir.Delete(recursive: true);
        }
    }
}
