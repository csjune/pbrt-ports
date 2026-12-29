# SPDX-License-Identifier: Apache-2.0
"""Small Decimal polynomial helpers for the binary64 table generators."""

from decimal import Decimal as D


def evaluate(p, x):
    result = D(0)
    for a in reversed(p):
        result = result * x + a
    return result


def derivative(p):
    return [k * p[k] for k in range(1, len(p))]


def solve(rows):
    # The interpolation nodes in each fit are distinct and ordered.
    for j, pivot in enumerate(rows):
        for i, row in enumerate(rows):
            if i != j:
                scale = row[j] / pivot[j]
                rows[i] = [a - scale * b for a, b in zip(row, pivot)]
    return [row[-1] / row[i] for i, row in enumerate(rows)]
