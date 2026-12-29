#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check that v4o covers the v4 tests, or that cpp covers the v4o tests."""

import argparse
from fnmatch import fnmatchcase
from pathlib import Path
import subprocess


def inventory(exe, pattern=None):
    args = [exe, "--list-tests", "--nthreads", "1"]
    if pattern:
        args += ["--test-filter", pattern]
    result = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE, timeout=30)
    suite = None
    names = set()
    for line in result.stdout.splitlines():
        # GoogleTest appends a description to each parameterized test.
        label = line.split("#", 1)[0].rstrip()
        if not label:
            continue
        if label.endswith(".") and not label.startswith(" "):
            suite = label
        elif suite and label.startswith("  "):
            name = suite + label.strip()
            if name in names:
                raise ValueError(f"{exe} registered {name} twice")
            names.add(name)
        else:
            raise ValueError(f"{exe} returned an unexpected test listing line {line!r}")
    if not names:
        raise ValueError(f"{exe} did not list any tests")
    return names


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--reference", type=Path, required=True)
    parser.add_argument("--reference-port", choices=("v4", "v4o"), default="v4o")
    args = parser.parse_args()
    candidate = "v4o" if args.reference_port == "v4" else "cpp"
    if args.candidate.samefile(args.reference):
        parser.error("candidate and reference must be different executables")
    expected = inventory(args.reference.resolve())
    actual = inventory(args.candidate.resolve())
    # The optimized ports exercise the same rotated grids on both the leaf
    # and fallback paths under a single, differently named suite.
    if (args.reference_port == "v4" and
            "Majorant.NanoVDBRotatedAndNegativeScale" in actual):
        covered = actual | {"NanoVDBMedium.MajorantGridRotatedAndNegativeScale"}
    else:
        covered = actual
    missing = expected - covered
    if missing:
        raise SystemExit(f"Missing {args.reference_port} tests in {candidate}\n" +
                         "\n".join(sorted(missing)))

    # Check ordinary and lazily instantiated tests without running their bodies.
    includes = ("AnalyticTestScenes/RenderTest.RadianceMatches/1??", "BilinearPatch.*")
    excludes = ("*/10?", "*.Offset")
    pattern = ":".join(includes) + "-" + ":".join(excludes)
    selected = {name for name in actual if any(fnmatchcase(name, p) for p in includes)
                and not any(fnmatchcase(name, p) for p in excludes)}
    filtered = inventory(args.candidate.resolve(), pattern)
    if selected != filtered:
        raise SystemExit("Incorrect filtered list\n" + "\n".join(sorted(selected ^ filtered)))
    print(f"PASS {len(actual)} {candidate} tests cover all {len(expected)} "
          f"{args.reference_port} tests, "
          f"{len(selected)} match the composite filter")


if __name__ == "__main__":
    main()
