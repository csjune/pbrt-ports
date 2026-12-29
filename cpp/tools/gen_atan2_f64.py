#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Generate the positive atan2 segment table with Python 3.10+.

Run without arguments for deterministic C data. --verify-centers checks
the calibration against the host's scalar atan2, which varies by platform.
The only observations are 241 integer offsets in units of 32 angle ULPs.
All polynomial coefficients and the abscissae are computed in Decimal.
"""

import argparse
from decimal import Decimal as D, localcontext
from fractions import Fraction
import math


# Offsets from the closest aligned grid point at each interval midpoint.
# Measured on Linux x86-64 using the round-to-nearest probes below.
OFFSETS = (
    883306890, -303941629, -1956171881, -307467728, -263965432, -2194965618, -949680125,
    2070118181, 2093043477, -1831275237, -872753732, 316861770, 1110945790, 321349122,
    -1496370407, 1410428168, -696610623, -735002170, 422084169, -414765427, -100361540,
    -1071399785, -1098821934, 736554922, 605585288, 638007057, -1089210917, 810305767,
    -108418835, 1076333981, -569547189, 1046838327, 788367757, 784575060, 623864103,
    -22719819, 740921370, -1046239302, -65285688, -205173953, -806417904, 937810620,
    -973391422, -830531126, 1049700993, 95593243, 434486146, -723370645, 737408296,
    -842544767, -399416457, -110489460, 458546586, 244236279, 463458735, -43506364,
    -351174609, -379501217, -242083290, 202115260, -191570868, -211508249, 430400551,
    397777389, 170029858, 421306708, 95339801, 36811559, -293656194, -6130761,
    350775855, -307874037, -274271938, -435734771, -286453483, -305590398, -482816657,
    -228548970, -483227175, 465231676, -322696891, 369881307, 443816297, 456723857,
    -208451234, 309647669, 333262490, 283903257, 340164943, -83691481, 289962061,
    147132015, -92887087, 86524446, 74117241, -335184832, 105628388, 171236375,
    -400604522, 246351168, -371134461, 449961780, -144902683, -200911568, -270711097,
    -238962604, -85465506, -258509158, -87022138, 169889348, 410685569, 215557523,
    -445253125, -74996460, 343483115, -51296707, -312851815, 436381766, -115670135,
    -401116866, 313405031, -210671226, 142704088, -114023060, -59622842, -32753971,
    -28035875, 132376745, 19988961, 83770794, -189353180, 41085203, 91234425,
    -87632451, 190893244, -22177998, -76831018, -197717615, 91539309, 177250712,
    -143093261, 156703117, 78370371, -90313785, -23430068, -107780411, -2212187,
    -90549809, -136957745, 137474681, 65605111, 104827183, -152737254, 109177616,
    174591475, -143989650, 86131617, -37378510, -184269624, 31157601, 118686997,
    106492956, 47961220, 58902209, 80302351, 168793727, -173450935, -7546248,
    81933288, 176629925, 94412775, -74599049, -125146467, -149408235, -70615691,
    137158860, -50352951, 151488735, 63043900, 131560326, -109123963, 44202600,
    -79108886, 903426, 77079110, -14816123, 152845776, 84009027, 14471563,
    -170074144, -8492404, 116147345, -23205046, 130040279, -20490763, -121714387,
    106968769, 68627795, 36743077, 84348561, -118768358, -120420713, 106890829,
    17081170, 63310790, -133742234, 121227152, -122191576, -50979928, 58335379,
    65360908, 18825289, -67373485, -76339001, 139318356, -79920833, -6251845,
    -152480393, -40983287, -105432149, -40624217, -66569071, -96519836, 10740353,
    -128078264, 20339764, 40997218, -50926003, 15400941, 45657596, 24553550,
    -45351733, -17847237, 131123739, -139697289, -115990456, 18496538, -52592350,
    112671712, -119572190, 102824763,
)


def atan(x):
    # Five half-angle reductions give |x| < 1/32 on this grid.
    for _ in range(5):
        x /= 1 + (1 + x * x).sqrt()
    z, p = x * x, D(0)
    for k in reversed(range(36)):
        p = 1 / D(2 * k + 1) - z * p
    return 32 * x * p


def evaluate(p, x):
    result = D(0)
    for a in reversed(p):
        result = result * x + a
    return result


def derivative(p):
    return [k * p[k] for k in range(1, len(p))]


def solve(rows):
    # The seven interpolation nodes remain distinct and ordered.
    for j, pivot in enumerate(rows):
        for i, row in enumerate(rows):
            if i != j:
                scale = row[j] / pivot[j]
                rows[i] = [a - scale * b for a, b in zip(row, pivot)]
    return [row[-1] / row[i] for i, row in enumerate(rows)]


def interval(n):
    # Half-width end segments cover the two limits 1/16 and 1.
    left = max(32, 2 * n - 1)
    right = min(512, 2 * n + 1)
    a, b = [(D(k) / 512).quantize(D('1e-7')) for k in (left, right)]
    return (a + b) / 2, (b - a) / 2 + D('1e-5')


def fit(x, h):
    # Relative minimax of atan(x + h*t) for -1 <= t <= 1.
    # Start with the extrema of T6. Each Remez step sets the relative
    # error to equal alternating values, then relocates interior extrema.
    a = D(3).sqrt() / 2
    nodes = [D(-1), -a, D('-.5'), D(0), D('.5'), a, D(1)]
    for step in range(5):
        rows = []
        for j, t in enumerate(nodes):
            f = atan(x + h * t)
            rows.append([D(1), t, t**2, t**3, t**4, t**5, (-1)**j * f, f])
        p = solve(rows)[:-1]
        if step == 4:
            break
        dp = derivative(p)
        ddp = derivative(dp)
        for j in range(1, 6):
            t = nodes[j]
            # Newton iteration on p' f - p f' = 0, f = atan(x + h*t).
            for _ in range(4):
                y = x + h * t
                f = atan(y)
                df = h / (1 + y * y)
                ddf = -2 * y * df * df
                v = evaluate(p, t)
                t -= (evaluate(dp, t) * f - v * df) / (evaluate(ddp, t) * f - v * ddf)
            nodes[j] = t
    return [a / h**k for k, a in enumerate(p)]


def inverse(p, y):
    t = (y - p[0]) / p[1]
    dp = derivative(p)
    for _ in range(4):
        t += (y - evaluate(p, t)) / evaluate(dp, t)
    return t


def measure_offset(x, h, p, unit):
    # In a rounded sum center + residual, the residual spacing doubles
    # at powers of two. Find such a boundary on either side of the center.
    grid = 32 * unit
    step = next(s * D(2)**k for k in range(-10, -15, -1) for s in (1, -1)
                if math.ulp(float(p[0] + s * D(2)**k)) == unit and
                abs(inverse(p, p[0] + s * D(2)**k)) < h - D('1.5e-5'))
    spacing = D(math.ulp(float(step)))
    origin = round(p[0] / grid)
    limit = int(D('1.1e-6') / grid) + 2
    lo, hi = origin - limit, origin + limit
    while lo < hi:
        k = (lo + hi) // 2
        y = k * grid + step + 4 * unit
        t = inverse(p, y)
        slope = evaluate(derivative(p), t)

        def crossing(i):
            # Ratios of exactly representable integers supply intermediate
            # arguments between consecutive representable abscissae.
            base = float(y + i * unit)
            a, b = -D('.04') * unit, D('.04') * unit
            while b - a > spacing / 16:
                m = (a + b) / 2
                q = x + t + ((i + D('.5')) * unit + m) / slope
                f = Fraction(q).limit_denominator(2**53 - 1)
                if math.atan2(f.numerator, f.denominator) > base:
                    b = m
                else:
                    a = m
            return (a + b) / 2

        # Odd and even ties move the two thresholds in opposite directions.
        # Their difference cancels the common local approximation error.
        width = (crossing(0) - crossing(1)) / spacing
        if min(abs(width - 1), abs(width - D('.5'))) > D('.1'):
            raise ValueError('host atan2 has a different rounding pattern')
        if (width > D('.75')) == (step > 0):
            hi = k
        else:
            lo = k + 1
    return lo - origin


def segment(n, offset, verify=False):
    x, h = interval(n)
    p = fit(x, h)
    unit = D(math.ulp(float(p[0])))
    if verify and measure_offset(x, h, p, unit) != offset:
        raise ValueError(f'unexpected rounding center in segment {n}')
    grid = 32 * unit
    y = (round(p[0] / grid) + offset) * grid
    a = float(x + inverse(p, y))
    shift = D(a) - x
    # Translate the fitted polynomial to the selected binary64 origin
    # before rounding the six coefficients. The constant has five spare
    # low bits so all quadrant shifts by pi/2 or pi remain exact.
    row = [a]
    for k in range(6):
        row.append(float(evaluate(p, shift) / math.factorial(k)))
        p = derivative(p)
    if D(row[1]) != y or abs(shift) >= D('1.1e-6'):
        raise ValueError(f'invalid calibration in segment {n}')
    return row


def table(verify=False):
    if len(OFFSETS) != 241:
        raise ValueError('expected 241 segments')
    with localcontext() as ctx:
        ctx.prec = 76
        for n, offset in enumerate(OFFSETS, 16):
            yield segment(n, offset, verify)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-centers', action='store_true',
                        help='require the same rounding centers on this CPU')
    args = parser.parse_args()
    for values in table(args.verify_centers):
        print('    {' + ', '.join(x.hex() for x in values) + '},')


if __name__ == '__main__':
    main()
