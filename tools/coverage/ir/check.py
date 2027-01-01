#!/usr/bin/env python3
"""Check direct branch counts, concurrent collection and control image parity."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import ctypes
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile

from instrument import instrument
from report import merge, summarize


PROBE = """define i32 @probe(i32 %x) nounwind memory(none) {
entry:
  %direct = icmp eq i32 %x, 0
  br i1 %direct, label %end, label %cases
cases:
  switch i32 %x, label %other [
    i32 1, label %shared
    i32 2, label %shared
  ]
shared:
  br label %end
other:
  br label %end
end:
  %result = phi i32 [ 0, %entry ], [ 4, %shared ], [ 5, %other ]
  ret i32 %result
orphan:
  unreachable
}
"""

SCENE = '''Film "rgb" "integer xresolution" 18 "integer yresolution" 12
LookAt 0 1.5 -5  0 1 0  0 1 0
Camera "perspective" "float fov" 40
Sampler "independent" "integer pixelsamples" 4
Integrator "path" "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [0.45 0.3 0.15]
AttributeBegin
  Translate 0 1 0
  Material "diffuse" "rgb reflectance" [0.6 0.2 0.1]
  Shape "sphere"
AttributeEnd
'''


def check_probe(directory):
    ir = directory / 'probe.ll'
    ir.write_text(PROBE)
    functions = []
    n = instrument(ir, functions)
    # Supply an observable array in lieu of the launcher's shared mapping.
    ir.write_text(ir.read_text().replace(
        '@__ir_cov.base = external hidden global ptr',
        f'@hits = global [{n} x i8] zeroinitializer\n@__ir_cov.base = hidden global ptr @hits'))
    subprocess.run([os.environ.get('LML') or 'lml', 'lint', ir], check=True)
    library = directory / 'probe.so'
    subprocess.run(['clang', '-O3', '-nostdlib', '-fPIC', '-shared', '-Wno-override-module',
                    ir, '-o', library], check=True)
    dll = ctypes.CDLL(str(library))
    hits = (ctypes.c_ubyte * n).in_dll(dll, 'hits')
    # Entry, true/false, switch, default/1/2, shared, other, exit.
    if n != 10 or len(functions[0]['blocks']) != 5:
        raise AssertionError('incorrect reachable CFG layout')
    for value, answer, indices in ((0, 0, {0, 1, 9}), (1, 4, {0, 2, 3, 5, 7, 9}),
                                   (2, 4, {0, 2, 3, 6, 7, 9}), (3, 5, {0, 2, 3, 4, 8, 9})):
        hits[:] = bytes(n)
        if dll.probe(value) != answer or {i for i, hit in enumerate(hits) if hit} != indices:
            raise AssertionError(f'incorrect outcomes for {value}: {list(hits)}')


def check_build(build, tmp):
    metadata = json.loads((build / 'map.json').read_text())
    (tmp / 'scene.pbrt').write_text(SCENE)
    flags = {'path': [], 'wave': ['--wavefront'], 'invalid': ['--wavefront', '--force-diffuse']}

    def run(program, case, directory):
        image = tmp / f'{program}-{case}-{directory.name}.pfm'
        proc = subprocess.run([build / program, '--nthreads', '1', '--seed', '37',
                               *flags[case], '--outfile', image, 'scene.pbrt'], cwd=tmp,
                              env=dict(os.environ, IR_COVERAGE_DIR=str(directory)),
                              capture_output=True)
        if case == 'invalid':
            if proc.returncode != 1 or image.exists() or b'--force-diffuse' not in proc.stderr:
                raise AssertionError(f'wrong error handling: {proc}')
            return
        if proc.returncode:
            raise AssertionError(f'render failed: {proc}')
        magic, dimensions, scale, raw = image.read_bytes().split(b'\n', 3)
        if (magic, dimensions, float(scale)) != (b'PF', b'18 12', -1.0):
            raise AssertionError(f'unexpected PFM header: {image}')
        pixels = struct.unpack('<648f', raw)
        if not all(map(math.isfinite, pixels)) or min(pixels) == max(pixels):
            raise AssertionError(f'invalid or constant image: {image}')
        return raw

    for name in flags:
        if run('control', name, tmp / name) != run('pbrt', name, tmp / name):
            raise AssertionError(f'{build}: {name} changed pixels')
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(lambda case: run('pbrt', case, tmp / 'shared'), flags))
    separate = merge(metadata, [tmp / name for name in flags])
    if separate != merge(metadata, [tmp / 'shared']):
        raise AssertionError(f'{build}: concurrent hit map differs from union')
    counts = summarize(metadata, separate)['totals']
    if any(not metric['covered'] for metric in counts.values()):
        raise AssertionError(f'{build}: missing hits {counts}')
    print(f"{build}: control images, failure path and concurrent collection passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('builds', type=Path, nargs='*')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        check_probe(Path(tmp))
    for build in args.builds:
        with tempfile.TemporaryDirectory() as tmp:
            check_build(build.resolve(), Path(tmp))


if __name__ == '__main__':
    main()
