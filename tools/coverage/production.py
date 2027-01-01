#!/usr/bin/env python3
"""Run small, separate coverage variants of three public pbrt-v4-scenes inputs."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import struct
from tempfile import TemporaryDirectory

from run import check_precision, digest, difference, reference_env, render, same_renderer, select


# Validate the root and all world assets, including landscape geometry
# and textures reached through the Barcelona pavilion includes. The night
# root is for full-resolution verification only, outside the six variants.
REVISION = '30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572'
SOURCES = {
    'ganesha': ('ganesha/ganesha.pbrt',
                'daaf17819122906025e6cc82ffd87c7d72330dfea5648f967b1c4f508f484e26',
                '42c5c0b7a30ba5fd4cc026b24b7f4a0a5f9a984d56a6027cbb56026829df59f0'),
    'bunny-cloud': ('bunny-cloud/bunny-cloud.pbrt',
                    '756dfd03579ecdd7efb23312346128d3d26072b4915af91445330c1e81a564a2',
                    '6af18d3524da6c88f9d224e51225c4cf1fa508cd36e443b5ea66026688192f24'),
    'pavilion-day': ('barcelona-pavilion/pavilion-day.pbrt',
                     '94f863e7885c12a0a65bfc5af9b9a726a99000f882de2e0565fd1f191e7193c1',
                     '5bdbff4dfb126b1164a411bd051581644bde05483bc40fed890d873288ff114d'),
    'pavilion-night': ('barcelona-pavilion/pavilion-night.pbrt',
                       'ef24f82116858679ca1cd1ca5729121762469b82b023bf3dbdb6cfd215901373',
                       '964170095c6fa2bfe4c5706e51aae96e3782c944d24c72b75c5faf5cd0aa9818'),
}


@dataclass(frozen=True)
class Variant:
    scene: str
    camera: str
    integrator: str
    sampler: str
    spp: int = 4
    wavefront: bool = False
    seed: int = 7

    @property
    def name(self):
        mode = 'wavefront-' if self.wavefront else ''
        return (f'production/{self.scene}/{self.camera}/{mode}{self.integrator}/'
                f'{self.sampler}/{self.spp}spp')

    @property
    def size(self):
        return (96, 48) if self.camera == 'spherical' else (96, 64)


CASES = (
    Variant('ganesha', 'orthographic', 'ambientocclusion', 'stratified'),
    Variant('ganesha', 'perspective', 'bdpt', 'paddedsobol'),
    Variant('bunny-cloud', 'orthographic', 'volpath', 'zsobol'),
    Variant('bunny-cloud', 'perspective', 'volpath', 'pmj02bn', wavefront=True),
    Variant('pavilion-day', 'spherical', 'path', 'independent', spp=2),
    Variant('pavilion-day', 'perspective', 'path', 'sobol', wavefront=True),
)


def load(scenes, scene, *, prepare=None):
    """Read a pinned scene, optionally preparing each batch of relative paths first."""
    name, root_hash, asset_hash = SOURCES[scene]

    def paths(refs, base=Path()):
        files = {}
        for ref in refs:
            relative = Path(os.path.normpath(base / ref))
            if relative.anchor or '..' in relative.parts or not relative.name:
                raise ValueError(f'{name}: invalid scene dependency {ref}')
            files[ref] = relative
        if prepare and files:
            prepare(set(files.values()))
        return files

    source = scenes / paths([name])[name]
    raw = source.read_bytes()
    if sha256(raw).hexdigest() != root_hash:
        raise ValueError(f'{name}: unexpected root scene SHA-256')
    header, world = raw.decode('utf-8').split('WorldBegin', 1)
    # All includes in these three roots are flat and relative to the scene.
    base = Path(name).parent
    includes = paths(re.findall(r'(?m)^Include\s+"([^"]+)"', world), base)
    texts = [world, *((scenes / f).read_text(encoding='utf-8') for f in includes.values())]
    refs = set(includes)
    for text in texts:
        refs.update(re.findall(r'"string filename"\s*(?:\[\s*)?"([^"]+)"', re.sub(r'#.*', '', text)))
    assets = {}
    signature = sha256()
    for ref, relative in paths(sorted(refs), base).items():
        asset = scenes / relative
        h = sha256()
        with asset.open('rb') as src:
            while chunk := src.read(1 << 20):
                h.update(chunk)
        signature.update(ref.encode() + b'\0' + h.digest())
        assets[relative] = asset
    if signature.hexdigest() != asset_hash:
        raise ValueError(f'{name}: unexpected asset SHA-256')
    return header, world, assets


def variant(case, header, world):
    """Preserve the original view transform, film calibration and entire world."""
    width, height = case.size
    sampler = ('"integer xsamples" 2 "integer ysamples" 2' if case.sampler == 'stratified'
               else f'"integer pixelsamples" {case.spp}')
    camera = None
    if case.camera == 'orthographic':
        window = '-96 96 -64 64' if case.scene == 'ganesha' else '-51 51 -34 34'
        camera = f'Camera "orthographic" "float screenwindow" [{window}]'
    elif case.camera == 'spherical':
        camera = 'Camera "spherical" "string mapping" "equirectangular"'
    if case.integrator == 'ambientocclusion':
        params = '"bool cossample" false "float maxdistance" 40'
    else:
        params = '"integer maxdepth" 8' if case.integrator == 'volpath' else '"integer maxdepth" 4'

    def replace(match):
        directive = match[1]
        if directive == 'Film':
            # Keep sensor, ISO, white balance and component limits.
            film = re.sub(r'\n[ \t]+"(?:integer [xy]resolution|string filename)"[^\n]*', '', match[0])
            return (f'{film}\n    "integer xresolution" {width} "integer yresolution" {height}'
                    ' "bool savefp16" false')
        if directive == 'Sampler':
            return f'Sampler "{case.sampler}" {sampler}'
        if directive == 'Camera':
            return camera or match[0]
        return ''  # Replace or supply the integrator immediately before WorldBegin.

    # Pinned files put continuation parameters on indented lines. A commented
    # camera in pavilion-day must never become the active camera.
    header = re.sub(r'(?m)^(Film|Sampler|Camera|Integrator) .*(?:\n[ \t]+".*)*', replace, header)
    return f'{header}Integrator "{case.integrator}" {params}\nWorldBegin{world}'


def exercise(case, inputs, renderer, reference, timeout):
    header, world, assets = inputs
    with TemporaryDirectory() as temp:
        root = Path(temp) / Path(SOURCES[case.scene][0]).parent
        root.mkdir()
        for relative, source in assets.items():
            target = Path(temp) / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.symlink_to(source)
        with (root / 'scene.pbrt').open('x', encoding='utf-8') as scene:
            scene.write(variant(case, header, world))

        def frame(exe, env=None):
            flags = ('--quiet', '--wavefront') if case.wavefront else ('--quiet',)
            return render(exe, root, 1, *case.size, seed=case.seed, flags=flags, timeout=timeout, env=env)

        try:
            image = frame(renderer)
            # render() already checks dimensions, finite samples and black frames.
            # Reject a view with an empty or constant central region as well.
            w, h = case.size
            middle = [struct.unpack_from('<3f', image, 12 * (y * w + x))
                      for y in range(h // 4, 3 * h // 4) for x in range(w // 4, 3 * w // 4)]
            if len(set(middle)) < 2 or sum(max(pixel) > 0 for pixel in middle) < len(middle) // 8:
                raise ValueError('Empty or constant central view')
            if reference:
                error = difference(frame(reference, env=reference_env(root)), image, w, h)
                if error:
                    raise ValueError(error)
        except Exception as exc:
            raise RuntimeError(f'{case.name} seed={case.seed}: {exc}') from exc
        return [case.name, case.seed, w, h, sha256(image).hexdigest()]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--scenes', type=Path, required=True, help='pbrt-v4-scenes checkout')
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--reference', type=Path)
    parser.add_argument('--fp64', action='store_true')
    parser.add_argument('--case', action='append', default=[], help='repeatable case name or glob')
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--timeout', type=int, default=180)
    args = parser.parse_args()
    if args.jobs < 1 or args.timeout < 1:
        parser.error('jobs and timeout must be positive')
    scenes = args.scenes.resolve(strict=True)
    renderer = args.renderer.resolve(strict=True)
    reference = args.reference and args.reference.resolve(strict=True)
    if reference and same_renderer(renderer, reference):
        parser.error('reference and candidate must be distinct')
    if (args.manifest.parent.resolve().is_relative_to(scenes) or
            args.manifest.resolve().is_relative_to(scenes)):
        parser.error('write the manifest outside the scene tree')
    if args.manifest.resolve() in (renderer, reference):
        parser.error('the manifest must be distinct from both executables')
    try:
        check_precision(renderer, args.fp64)
        if reference:
            check_precision(reference, args.fp64)
        selected = select(CASES, args.case)
        inputs = {scene: load(scenes, scene) for scene in sorted({case.scene for case in selected})}
    except (OSError, ValueError) as exc:
        parser.error(str(exc))

    def run(case):
        return exercise(case, inputs[case.scene], renderer, reference, args.timeout)

    with ThreadPoolExecutor(args.jobs) as pool:
        rows = sorted(pool.map(run, selected))
    summary = dict(precision=64 if args.fp64 else 32, cases=len(selected), frames=len(rows),
                   rgb_sha256=digest(rows))
    # Replace the manifest entry atomically, without following an existing link.
    with TemporaryDirectory(dir=args.manifest.parent) as temp:
        output = Path(temp) / 'manifest.json'
        output.write_text(json.dumps(dict(summary, images=rows), indent=2) + '\n', encoding='utf-8')
        output.replace(args.manifest)
    print(json.dumps(summary), flush=True)


if __name__ == '__main__':
    main()
