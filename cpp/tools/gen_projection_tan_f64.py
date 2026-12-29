#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Print the binary64 projection tangent data to stdout, using only Python's stdlib.

Run from cpp with
    python3 tools/gen_projection_tan_f64.py > src/pbrt/util/projection_tan_f64.inc

The offsets are calibration data. For each bin around k/256, uniform angles
were used to compare binary64 projection against CPU tan on Linux x86-64
with FMA. A center within 1e-8 radians of the nominal bin center was chosen
to match the CPU rounding and keep both tan and cot within 0.001 ulp of
their rounded values. No scene or pixel inputs enter the fit.

Store the shifts in units of 2**-57 radians, the spacing in the lowest bin.
Generate all function values and polynomial coefficients with Decimal so
the host libm and floating-point contraction settings cannot affect output.
The optional --verify-centers also checks the host's scalar tangent, which
can differ across platforms.
"""
import argparse
from decimal import Decimal as D, localcontext
import math

OFFSETS = (
    1017330368, 909434912, 1242285728, -105347932, -939587266, -611143138,
    31262702, -703867774, -1207292946, -955666602, -922335602, 1317700038,
    -42050250, 1185226890, -1327148974, -26970360, 866010708, -1190943648,
    855787508, 912579204, -1250114016, 398567748, -118174088, -1239272004,
    187175988, -917734032, 1306338888, -1216926540, -798677376, -523022716,
    -163308632, 1033005372, -1139085472, 141659344, -835445416, 1094447748,
    621145280, -1401909328, -329486260, 719917816, 1156884728, -763886792,
    400049836, 1373189036, 1391700440, -169453836, 856510680, 122120396,
    811638160, 474129552, 695914648, 366008232, -1154345464, 430970752,
    -135737192, -1195265304, -134156288, -233647280, 754323160, 7242760,
    -521246376, -1241078528, 898317464, 967605528, -505887112, 7247168,
    -576604008, -662052960, -1081852344, 1146732704, -1096103120, 1173955712,
    1339304440, 986381904, 414465744, -1371111664, -1058041464, -745946384,
    307552600, 391845312, 710055560, -909114088, -555446776, -1232031952,
    398043000, 662160800, 553007952, 1075999288, 264313560, -597460928,
    -638902520, -1348279744, 675650144, 1411614816, -1265152320, 336038504,
    8982152, -139258544, 1277345984, -668688904, -359354120, -250032864,
    -764466000, -208350392, 1320370192, -653741384, 1375220816, 225280768,
    -85956600, -907346336, -798061448, -371918640, -499081216, -180910400,
    -298837136, 115567600, -703945680, 930492032, -238644720, -261008208,
    802019904, 484512768, 1292842320, 263243936, 653331248, -795373696,
    -649576272, -1113462256, -913747152, 314102368, 1330473712, -871907936,
    1121543056, 1004706304, -1433276128, -393967344, -395226448, -65375728,
    -150325472, 1131316064, -873896944, -76714848, 1228209856, 1063057392,
    1384164752, 1240446544, 56413024, 860254576, 805459792, 1438595088,
    1289817648, 382078480, -110694240, 124677808, 1024644016, -830494512,
    857425568, -1052227360, -1211287216, 14468096, 788344768, -343897952,
    255631456, -370397376, 1027839584, -1419282384, -882509680, -983524720,
    -990971808, 81365808, -1051392176, 1233920048, -236625056, 577586592,
    621435552, 1211073248, 542114784, -1080475376, 613300784, 341579120,
    576920464, 1173848704, -60265232, -664515488, -454585488, 1129468400,
)


def tangent_series(count):
    """Coefficients of tan(x)/x in z=x*x from tan'(x) = 1 + tan(x)**2."""
    a = [D(1)]
    for k in range(1, count):
        a.append(sum(a[j] * a[k - 1 - j] for j in range(k)) / (2*k + 1))
    return a


def value(poly, x):
    result = D(0)
    for coefficient in reversed(poly):
        result = x * result + coefficient
    return result


def derivative(poly):
    return [i * c for i, c in enumerate(poly) if i]


def solve(rows):
    for k, row in enumerate(rows):
        row[:] = [v / row[k] for v in row]
        for j, other in enumerate(rows):
            if j != k:
                other[:] = [u - other[k] * v for u, v in zip(other, row)]
    return [row[-1] for row in rows]


def minimax(n, limit):
    """Remez exchange for (tan(x)-x)/x**3 on 0 <= x*x <= limit."""
    series = tangent_series(32)[1:]
    # Seed the exchange with the extrema of a scaled Chebyshev polynomial.
    points = [D(0)] + [limit * (1 - sincos(D(math.pi)*k/n)[1]) / 2
                       for k in range(1, n)] + [limit]
    for _ in range(5):
        # Equal and alternating errors at the n+1 extrema.
        rows = [[D(1)] + [z**j for j in range(1, n)] +
                [D((-1)**i), value(series, z)] for i, z in enumerate(points)]
        poly = solve(rows)[:-1]
        error = series.copy()
        for k, c in enumerate(poly):
            error[k] -= c
        first = derivative(error)
        second = derivative(first)
        for k in range(1, n):
            z = points[k]
            for _ in range(6):
                z -= value(first, z) / value(second, z)
            points[k] = z
    return poly


def sincos(x):
    sine, cosine = x, D(1)
    s, c = x, D(1)
    for i in range(2, 90, 2):
        s *= -x*x / (i*(i+1))
        c *= -x*x / (i*(i-1))
        sine += s
        cosine += c
    return sine, cosine


def centers():
    if len(OFFSETS) != 186:
        raise ValueError("expected bins 16 through 201")
    series = tangent_series(150)
    for k, shift in enumerate(OFFSETS, 16):
        q = D(k)/256 + D(shift)/2**57
        s, c = sincos(q)
        t, cot = s/c, c/s
        # Cross-check the two Taylor series against the independent
        # differential-equation recurrence used for the minimax kernels.
        check = q * value(series, q*q)
        if D(float(q)) != q or abs(q - D(k)/256) > D('1e-8'):
            raise ValueError(f"unrepresentable or out-of-bin center at {k}")
        for exact, other in ((t, check), (cot, 1/check)):
            rounded = float(exact)
            error = abs(exact - D(rounded)) / D(math.ulp(rounded))
            if rounded != float(other) or error > D('0.001'):
                raise ValueError(f"insufficient precision in bin {k}")
        yield q, t, cot


def verify_centers(grid, residual):
    # Probe the direct tangent branch throughout each bin. The separated
    # products on Python < 3.13 give the same slopes on this dyadic grid.
    fma = getattr(math, 'fma', lambda x, y, z: x*y + z)
    p3, p5 = map(float, residual)
    lower = float.fromhex('0x1.f212dp-5')
    upper = float.fromhex('0x1.92f1ap-1')
    for k, point in enumerate(grid, 16):
        q, t, cot = map(float, point)
        for i in range(8192):
            x = k/256 + (i + 0.5 - 4096)/2**21
            if not lower <= x < upper:
                continue
            r = x - q
            z = r*r
            dr = fma(r*z, fma(z, p5, p3), r)
            if t + (t + cot)*dr/(cot - dr) != math.tan(x):
                raise ValueError(f"host tangent differs in bin {k} at {x.hex()}")


def row(numbers):
    return ', '.join(float(x).hex() for x in numbers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-centers', action='store_true',
                        help='also check projection rounding against the host tangent')
    args = parser.parse_args()
    with localcontext() as ctx:
        ctx.prec = 90
        small = minimax(5, D('0.0037'))
        residual = minimax(2, D('0.000004'))
        grid = list(centers())
    if args.verify_centers:
        verify_centers(grid, residual)
    print('// Generated by cpp/tools/gen_projection_tan_f64.py. Do not edit.')
    print('static constexpr double tanSmall[] = {' + row(small) + '};')
    print('static constexpr double tanResidual[] = {' + row(residual) + '};')
    print('// q, tan(q), cot(q) for bins 16 through 201.')
    print('static constexpr double tanGrid[][3] = {')
    for point in grid:
        print('    {' + row(point) + '},')
    print('};')


if __name__ == '__main__':
    main()
