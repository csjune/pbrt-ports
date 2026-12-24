// pbrt is Copyright(c) 1998-2023 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/cmd/nanovdb2pbrt.cpp

using System.Globalization;
using System.Text;

namespace Pbrt.NanoVDB2Pbrt;

public static class Program
{
    private static NanoVDBGridHandle? readGrid(string filename, string gridName)
    {
        NanoVDBGridHandle? grid = null;
        try
        {
            grid = NanoVDBIO.ReadGrid(filename, gridName);
        }
        catch (NanoVDBException e)
        {
            ErrorExit($"nanovdb: {filename}: {e.Message}");
        }

        if (grid != null)
        {
            if (!grid.IsFogVolume() && !grid.IsUnknown())
                ErrorExit($"{filename}: \"{gridName}\" isn't a FogVolume grid?");

            LOG_VERBOSE($"{filename}: found {grid.ActiveVoxelCount()} \"{gridName}\" voxels");
        }

        return grid;
    }

    private static void usage(string? msg = null)
    {
        if (!string.IsNullOrEmpty(msg))
            Console.Error.Write($"nanovdb2pbrt: {msg}\n\n");

        Console.Error.Write("""
            usage: nanovdb2pbrt [<options>] <filename.nvdb>

            Options:
              --grid <name>        Name of grid to extract. Default: "density"
              --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0

            """);
        Environment.Exit(string.IsNullOrEmpty(msg) ? 0 : 1);
    }

    public static int Main(string[] argv)
    {
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            if (e.ExceptionObject is FatalErrorException)
                Environment.Exit(1);
        };
        try
        {
            return Run(argv);
        }
        catch (FatalErrorException)
        {
            // (The error has been reported.)
            return 1;
        }
    }

    private static int Run(string[] argv)
    {
        List<string> args = GetCommandLineArguments(argv);

        static void onError(string err)
        {
            usage(err);
            Environment.Exit(1);
        }

        string filename = "";
        string grid = "density";
        int downsample = 0;
        for (int iter = 0; iter < args.Count; ++iter)
        {
            if (args[iter].Length == 0 || args[iter][0] != '-')
            {
                if (filename.Length == 0)
                    filename = args[iter];
                else
                {
                    usage();
                    Environment.Exit(1);
                }
            }
            else if (ParseArg(args, ref iter, "downsample", ref downsample, onError) ||
                     ParseArg(args, ref iter, "grid", ref grid, onError))
            {
                // success
            }
            else
            {
                usage();
                Environment.Exit(1);
            }
        }

        if (filename.Length == 0)
            usage("must specify a nanovdb filename");
        if (downsample < 0)
            usage("--downsample must be non-negative");

        NanoVDBGridHandle? nanoGrid = readGrid(filename, grid);
        if (nanoGrid == null)
            ErrorExit($"{filename}: didn't find \"{grid}\" grid.");
        NanoVDBFloatGrid floatGrid = nanoGrid!.FloatGrid()!;

        var bmin = floatGrid.WorldBBoxMin();
        var bmax = floatGrid.WorldBBoxMax();
        Bounds3f bounds = new(new Point3f((Float)bmin.x, (Float)bmin.y, (Float)bmin.z),
                              new Point3f((Float)bmax.x, (Float)bmax.y, (Float)bmax.z));

        List<Float> values = [];

        var (imin, imax) = floatGrid.IndexBBox();
        long x0 = imin.x, x1 = (long)imax.x + 1;
        long y0 = imin.y, y1 = (long)imax.y + 1;
        long z0 = imin.z, z1 = (long)imax.z + 1;

        long step = downsample > 0 ? (1L << Math.Min(downsample, 30)) : 1L;
        long nx = (1 + x1 - x0 + step - 1) / step;
        long ny = (1 + y1 - y0 + step - 1) / step;
        long nz = (1 + z1 - z0 + step - 1) / step;

        NanoVDBFloatGrid.Accessor accessor = new(floatGrid);
        if (step == 1)
        {
            for (long z = z0; z <= z1; ++z)
                for (long y = y0; y <= y1; ++y)
                    for (long x = x0; x <= x1; ++x)
                        values.Add(accessor.GetValue((int)x, (int)y, (int)z));
        }
        else
        {
            for (long z = z0; z <= z1; z += step)
            {
                long ze = Math.Min(z + step - 1, z1);
                for (long y = y0; y <= y1; y += step)
                {
                    long ye = Math.Min(y + step - 1, y1);
                    for (long x = x0; x <= x1; x += step)
                    {
                        long xe = Math.Min(x + step - 1, x1);
                        double acc = 0.0;
                        long nBox = 0;
                        for (long zz = z; zz <= ze; ++zz)
                            for (long yy = y; yy <= ye; ++yy)
                                for (long xx = x; xx <= xe; ++xx)
                                {
                                    acc += accessor.GetValue((int)xx, (int)yy, (int)zz);
                                    ++nBox;
                                }
                        values.Add(nBox > 0 ? (Float)(float)(acc / nBox) : 0);
                    }
                }
            }
        }

        using Stream stdout = Console.OpenStandardOutput();
        using StreamWriter w = new(stdout, new UTF8Encoding(false), 1 << 20);
        CultureInfo ci = CultureInfo.InvariantCulture;
        static string F(double v) => v.ToString("F6", CultureInfo.InvariantCulture);
        w.Write(string.Create(ci, $"\"integer nx\" {nx} \"integer ny\" {ny}  \"integer nz\" {nz}\n"));
        w.Write($"\t\"point3 p0\" [ {F(bounds.pMin.x)} {F(bounds.pMin.y)} {F(bounds.pMin.z)} ] " +
                $"\"point3 p1\" [ {F(bounds.pMax.x)} {F(bounds.pMax.y)} {F(bounds.pMax.z)} ]\n");
        w.Write($"\t\"float {grid}\" [\n");
        for (int i = 0; i < values.Count; ++i)
        {
            Float d = values[i];
            if (d == 0) w.Write("0 ");
            else { w.Write(F(d)); w.Write(' '); }
            if ((i % 20) == 19) w.Write('\n');
        }
        w.Write("]\n");
        return 0;
    }
}
