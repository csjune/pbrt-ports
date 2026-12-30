#!/usr/bin/env python3
"""Exercise the Minst renderer and all six companion programs in one build."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from check_cli_flags import BASE_SCENE, read_pfm, run_cli_checks
from check_companion_cli import companions
from check_minst_motion import check_motion


TOOLS = Path(__file__).resolve().parent


def check_libraries(binary):
    for name in ('pbrt', 'imgtool', 'pspec', 'rgb2spec_opt', 'plytool', 'nanovdb2pbrt',
                 'cyhair2pbrt', 'pbrt_test', 'imgtool_test'):
        exe = binary(name)
        if os.name == 'nt':
            contents = subprocess.check_output(['llvm-readobj', '--coff-imports', exe], text=True)
            blocks = re.findall(r'^\s*(?:Delay)?Import\s*\{\s*$', contents, re.MULTILINE)
            imports = re.findall(r'^\s*Name:\s*(.+)$', contents, re.MULTILINE)
            libs = {lib.strip().lower() for lib in imports}
            assert len(blocks) == len(imports) and 'kernel32.dll' in libs, (exe, libs)
            assert libs <= {'kernel32.dll', 'ws2_32.dll'}, (exe, libs)
        elif sys.platform == 'darwin':
            contents = subprocess.check_output(['otool', '-L', exe], text=True)
            libs = [line.split()[0] for line in contents.splitlines()[1:] if line.strip()]
            assert libs == ['/usr/lib/libSystem.B.dylib'], (exe, libs)
        else:
            contents = subprocess.check_output(['llvm-readobj', '--needed-libs', exe], text=True)
            assert re.search(r'NeededLibraries\s*\[\s*\]', contents), (exe, contents)
    print('Verified Zero-CRT for seven tools and both unit test binaries')


def multiple_files(renderer, work):
    """Each top-level file continues the scene and sets its own search directory."""
    scene = BASE_SCENE.format(w=16, h=12, spp=2)
    scene = scene.replace('Material ', 'AttributeBegin\nMaterial ') + 'AttributeEnd\n'
    whole = work / 'complete.pbrt'
    whole.write_text(scene, encoding='ascii')
    parts = []
    split = scene.index('Shape ')
    for name, text in [('setup', scene[:split]), ('geometry', scene[split:])]:
        folder = work / name
        folder.mkdir()
        part = folder / 'part.pbrt'
        part.write_text(text, encoding='ascii')
        (folder / 'load.pbrt').write_text('Include "part.pbrt"\n', encoding='ascii')
        parts.append(part)
    includes = [p.with_name('load.pbrt') for p in parts]

    def call(*args, check=True):
        return subprocess.run([renderer, '--quiet', '--nthreads', '1', *args], cwd=work,
                              capture_output=True, check=check, timeout=60)

    def render(paths):
        out = work / 'scene.pfm'
        out.unlink(missing_ok=True)
        call('--spp', '1', '--outfile', out, *paths)
        w, h, pixels = read_pfm(out)
        assert (w, h) == (16, 12) and max(pixels) > 0
        return pixels

    expected = render([whole])
    assert render(parts) == expected
    assert render(includes) == expected
    for flag in ('--format', '--upgrade', '--toply'):
        result = call(flag, whole).stdout
        assert result and call(flag, *parts).stdout == result, flag
    for paths in (['missing.pbrt', whole], [parts[0], 'missing.pbrt', parts[1]]):
        out = work / 'missing.pfm'
        error = call('--spp', '1', '--outfile', out, *paths, check=False)
        assert error.returncode > 0 and not out.exists(), error.stderr[:500]


def check_force_diffuse(renderer, work):
    scene = work / 'force.pbrt'
    out = work / 'force.pfm'
    body = BASE_SCENE.format(w=8, h=8, spp=1)

    def render(option, *flags):
        scene.write_text(option + '\n' + body, encoding='ascii')
        out.unlink(missing_ok=True)
        return subprocess.run([renderer, '--quiet', '--nthreads', '1', '--wavefront',
                               *flags, '--outfile', out, scene], cwd=work,
                              capture_output=True, timeout=30)

    for option, flags in [('', ['--force-diffuse']), ('Option "forceDiffuse" true', [])]:
        error = render(option, *flags)
        assert error.returncode == 1, (error.returncode, error.stderr[:500])
        assert b'wavefront' in error.stderr and b'--force-diffuse' in error.stderr
        assert not out.exists()
    # Like v4, evaluate the effective value after all scene options.
    render('Option "forcediffuse" false', '--force-diffuse').check_returncode()
    assert read_pfm(out)[:2] == (8, 8)


def check_renderer_suites(renderer, *, fp64):
    for name in ('mesh_cli', 'film_cli', 'sppm', 'function', 'portal_bdpt', 'transport_cli',
                 'surface_cli', 'parity_cli'):
        flags = ['--fp64'] if fp64 and name in ('portal_bdpt', 'transport_cli', 'surface_cli') else []
        if name == 'film_cli':
            flags = ['--check-camera-errors']
        if name == 'function' and fp64:
            flags = ['--double']
        subprocess.run([sys.executable, TOOLS / f'check_{name}.py', *flags, renderer], check=True)
    subprocess.run([sys.executable, TOOLS.parent / 'll/tests/check_film.py', renderer], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path, help='Directory holding all seven programs')
    parser.add_argument('--fp64', action='store_true')
    parser.add_argument('--check-libraries', action='store_true',
                        help='Check the dependencies of all tools and test binaries')
    args = parser.parse_args()
    if not __debug__:
        parser.error('These checks require Python assertions')
    suffix = '.exe' if os.name == 'nt' else ''

    def binary(name):
        return (args.build / (name + suffix)).resolve(strict=True)

    renderer = binary('pbrt')
    if args.check_libraries:
        check_libraries(binary)
    with tempfile.TemporaryDirectory(prefix='minst-cli-') as temp:
        companions(binary, Path(temp))
        multiple_files(renderer, Path(temp))
        check_force_diffuse(renderer, Path(temp))
    run_cli_checks(renderer, 'minst', fp64=args.fp64)
    check_motion(renderer, binary('imgtool'))
    check_renderer_suites(renderer, fp64=args.fp64)
    print(f'All Minst CLI checks passed for {args.build}')


if __name__ == '__main__':
    main()
