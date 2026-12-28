#!/usr/bin/env python3
"""Exercise the Minst renderer and all six companion programs in one build."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from check_cli_flags import run_cli_checks
from check_companion_cli import companions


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
    run_cli_checks(renderer, 'minst')
    for name in ('mesh_cli', 'film_cli', 'sppm', 'portal_bdpt', 'transport_cli',
                 'surface_cli', 'parity_cli'):
        flags = ['--fp64'] if args.fp64 and name in ('portal_bdpt', 'transport_cli', 'surface_cli') else []
        subprocess.run([sys.executable, TOOLS / f'check_{name}.py', *flags, renderer], check=True)
    subprocess.run([sys.executable, TOOLS.parent / 'll/tests/check_film.py', renderer], check=True)
    print(f'All Minst CLI checks passed for {args.build}')


if __name__ == '__main__':
    main()
