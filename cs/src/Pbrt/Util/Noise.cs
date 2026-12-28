// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/noise.h and noise.cpp

using System.Runtime.InteropServices;

namespace Pbrt;

public static partial class Util
{
    // Perlin Noise Data
    private const int NoisePermSize = 256;
    private static ReadOnlySpan<int> NoisePerm =>
    [
        151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225, 140, 36, 103,
        30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148, 247, 120, 234, 75, 0, 26,
        197, 62, 94, 252, 219, 203, 117, 35, 11, 32, 57, 177, 33, 88, 237, 149, 56, 87, 174,
        20, 125, 136, 171, 168, 68, 175, 74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231,
        83, 111, 229, 122, 60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143,
        54, 65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169, 200, 196,
        135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64, 52, 217, 226, 250, 124,
        123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212, 207, 206, 59, 227, 47, 16, 58, 17,
        182, 189, 28, 42, 223, 183, 170, 213, 119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101,
        155, 167, 43, 172, 9, 129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185,
        112, 104, 218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241, 81,
        51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157, 184, 84, 204, 176,
        115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93, 222, 114, 67, 29, 24, 72, 243,
        141, 128, 195, 78, 66, 215, 61, 156, 180, 151, 160, 137, 91, 90, 15, 131, 13, 201, 95,
        96, 53, 194, 233, 7, 225, 140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23,
        190, 6, 148, 247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32,
        57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175, 74, 165, 71,
        134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122, 60, 211, 133, 230, 220, 105,
        92, 41, 55, 46, 245, 40, 244, 102, 143, 54, 65, 25, 63, 161, 1, 216, 80, 73, 209,
        76, 132, 187, 208, 89, 18, 169, 200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198,
        173, 186, 3, 64, 52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85,
        212, 207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213, 119, 248,
        152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9, 129, 22, 39, 253, 19,
        98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104, 218, 246, 97, 228, 251, 34, 242, 193,
        238, 210, 144, 12, 191, 179, 162, 241, 81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214,
        31, 181, 199, 106, 157, 184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236,
        205, 93, 222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180,
    ];

    // Noise Function Definitions
    public static Float Noise(Float x, Float y = .5f, Float z = .5f)
    {
        // Compute noise cell coordinates and offsets
        // Avoid overflow when computing deltas if the coordinates are too large to store in
        // int32s, skipping expensive fmodf when already in a safe range.
        if (!(FMath.Abs(x) < (Float)(1 << 20)))
            x %= (Float)(1 << 30);
        if (!(FMath.Abs(y) < (Float)(1 << 20)))
            y %= (Float)(1 << 30);
        if (!(FMath.Abs(z) < (Float)(1 << 20)))
            z %= (Float)(1 << 30);
        int ix = (int)FMath.Floor(x), iy = (int)FMath.Floor(y), iz = (int)FMath.Floor(z);
        Float dx = x - ix, dy = y - iy, dz = z - iz;

        // Compute gradient weights
        ix &= NoisePermSize - 1;
        iy &= NoisePermSize - 1;
        iz &= NoisePermSize - 1;
        ref int perm = ref MemoryMarshal.GetReference(NoisePerm);
        Float w000 = Grad(ref perm, ix, iy, iz, dx, dy, dz);
        Float w100 = Grad(ref perm, ix + 1, iy, iz, dx - 1, dy, dz);
        Float w010 = Grad(ref perm, ix, iy + 1, iz, dx, dy - 1, dz);
        Float w110 = Grad(ref perm, ix + 1, iy + 1, iz, dx - 1, dy - 1, dz);
        Float w001 = Grad(ref perm, ix, iy, iz + 1, dx, dy, dz - 1);
        Float w101 = Grad(ref perm, ix + 1, iy, iz + 1, dx - 1, dy, dz - 1);
        Float w011 = Grad(ref perm, ix, iy + 1, iz + 1, dx, dy - 1, dz - 1);
        Float w111 = Grad(ref perm, ix + 1, iy + 1, iz + 1, dx - 1, dy - 1, dz - 1);

        // Compute trilinear interpolation of weights
        Float wx = NoiseWeight(dx), wy = NoiseWeight(dy), wz = NoiseWeight(dz);
        Float x00 = Lerp(wx, w000, w100);
        Float x10 = Lerp(wx, w010, w110);
        Float x01 = Lerp(wx, w001, w101);
        Float x11 = Lerp(wx, w011, w111);
        Float y0 = Lerp(wy, x00, x10);
        Float y1 = Lerp(wy, x01, x11);
        return Lerp(wz, y0, y1);
    }

    public static Float Noise(Point3f p) => Noise(p.x, p.y, p.z);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float Grad(ref int perm, int x, int y, int z, Float dx, Float dy, Float dz)
    {
        int h = Unsafe.Add(ref perm, Unsafe.Add(ref perm, Unsafe.Add(ref perm, x) + y) + z);
        h &= 15;
        Float u = h < 8 || h == 12 || h == 13 ? dx : dy;
        Float v = h < 4 || h == 12 || h == 13 ? dy : dz;
        return ((h & 1) != 0 ? -u : u) + ((h & 2) != 0 ? -v : v);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float NoiseWeight(Float t)
    {
        // Keep v4's Pow<5>, Pow<4>, Pow<3> order for bump-map differences.
        Float t2 = t * t, t4 = t2 * t2;
        return 6 * (t4 * t) - 15 * t4 + 10 * (t2 * t);
    }

    public static Vector3f DNoise(Point3f p)
    {
        Float delta = .01f;
        Float n = Noise(p);
        Point3f noiseDelta = new(Noise(p + new Vector3f(delta, 0, 0)), Noise(p + new Vector3f(0, delta, 0)),
                                 Noise(p + new Vector3f(0, 0, delta)));
        return (noiseDelta - new Point3f(n, n, n)) / delta;
    }

    public static Float FBm(Point3f p, Vector3f dpdx, Vector3f dpdy, Float omega, int maxOctaves)
    {
        // Compute number of octaves for antialiased FBm
        Float len2 = Max(LengthSquared(dpdx), LengthSquared(dpdy));
        Float n = Clamp(-1 - Log2(len2) / 2, 0, maxOctaves);
        int nInt = (int)FMath.Floor(n);

        // Compute sum of octaves of noise for FBm
        Float sum = 0, lambda = 1, o = 1;
        for (int i = 0; i < nInt; ++i)
        {
            sum += o * Noise(lambda * p);
            lambda *= 1.99f;
            o *= omega;
        }
        Float nPartial = n - nInt;
        sum += o * SmoothStep(nPartial, .3f, .7f) * Noise(lambda * p);

        return sum;
    }

    public static Float Turbulence(Point3f p, Vector3f dpdx, Vector3f dpdy, Float omega, int maxOctaves)
    {
        // Compute number of octaves for antialiased FBm
        Float len2 = Max(LengthSquared(dpdx), LengthSquared(dpdy));
        Float n = Clamp(-1 - Log2(len2) / 2, 0, maxOctaves);
        int nInt = (int)FMath.Floor(n);

        // Compute sum of octaves of noise for turbulence
        Float sum = 0, lambda = 1, o = 1;
        for (int i = 0; i < nInt; ++i)
        {
            sum += o * FMath.Abs(Noise(lambda * p));
            lambda *= 1.99f;
            o *= omega;
        }

        // Account for contributions of clamped octaves in turbulence
        Float nPartial = n - nInt;
        sum += o * Lerp(SmoothStep(nPartial, .3f, .7f), (Float)0.2, FMath.Abs(Noise(lambda * p)));
        for (int i = nInt; i < maxOctaves; ++i)
        {
            sum += o * 0.2f;
            o *= omega;
        }

        return sum;
    }
}
