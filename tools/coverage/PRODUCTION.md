# Optional coverage runs with public scenes

[production.py](production.py) adds six small workloads derived from three
[pbrt-v4-scenes inputs](https://github.com/mmp/pbrt-v4-scenes/tree/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572).
They supplement the [synthetic workload](README.md). The original
[19-scene accuracy results](../../docs/CPU_PARITY.md#eight-renderer-scene-comparison) keep their
published resolutions, sampling budgets and settings. Record these six
variants separately.

| Scene | Camera | CPU integrator | Sampler | Size | SPP |
|---|---|---|---|---:|---:|
| ganesha | Orthographic | Ambient occlusion | Stratified 2×2 | 96×64 | 4 |
| ganesha | Perspective | BDPT, depth 4 | Padded Sobol | 96×64 | 4 |
| bunny-cloud | Orthographic | Volpath, depth 8 | ZSobol | 96×64 | 4 |
| bunny-cloud | Perspective | Wavefront volpath, depth 8 | PMJ02BN | 96×64 | 4 |
| pavilion-day | Equirectangular | Path, depth 4 | Independent | 96×48 | 2 |
| pavilion-day | Perspective | Wavefront path, depth 4 | Sobol | 96×64 | 4 |

Each case uses seed 7, one renderer thread and a float RGB PFM with
`savefp16=false`. The original world, view transform, film calibration
and pixel filter are retained. Perspective cases also retain the original
lens settings. Orthographic windows span 192×128 scene units for ganesha
and 102×68 for bunny-cloud. Ambient occlusion uses uniform hemisphere
sampling with a maximum distance of 40.

## Prepare the scenes

Point `SCENES` at a checkout of revision `30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572`
or use [fetch_production.py](fetch_production.py) to fill a local cache.
The helper uses the Python standard library to fetch only the selected files
from the pinned upstream revision. All six variants share 162 files
(521 MB), including the landscape assets used by the pavilion.

```bash
SCENES="$HOME/.cache/pbrt-production"
python3 -B tools/coverage/fetch_production.py --scenes "$SCENES"
```

To fetch a subset, pass the same `--case` patterns to both scripts.
For example, `--case 'production/bunny-cloud/*'` needs three files (99 MB).
The helper defaults to eight parallel downloads and a 120-second socket
timeout. It verifies the SHA-256 of each root and its asset set before
adding files. Existing files stay in place. If they fail verification,
check for local edits or choose a fresh directory. Use a writable cache
on a filesystem that supports hard links, with no symlinks in asset paths.

### Verify the full-size pavilion inputs

Both original Barcelona Pavilion scenes include `geometry.pbrt`, which
references 14 meshes and 21 textures under the sibling `landscape/`
directory. A checkout of just `barcelona-pavilion/` is incomplete. Check
the 158 unique files for both views before using either full-size result.

```bash
python3 -B tools/coverage/fetch_production.py --scenes "$SCENES" \
    --input pavilion-day --input pavilion-night --offline
```

`--offline` reads the current files without downloading or writing data.
Omit it to populate missing files in a writable cache. Use `--input` for
the original scene roots or `--case` for coverage variants. The separate
night input does not change the six variants or their default asset set.

## Run

The runner checks the hashes again and builds each variant in a fresh
temporary tree using symlinks to the original inputs. Store manifests and
profiles outside the scene tree.

```bash
work=$(mktemp -d)
python3 -B tools/coverage/production.py "$RENDERER" --scenes "$SCENES" \
    --manifest "$work/production.json" --reference "$REFERENCE"
python3 -B tools/coverage/production.py "$DOUBLE_RENDERER" --scenes "$SCENES" \
    --manifest "$work/production-double.json" --fp64 --case 'production/bunny-cloud/*'
```

Use `--fp64` with an FP64 binary. The driver checks the selected precision
against [available build metadata](README.md#shared-workload). The optional
`--reference` compares all decoded RGB values byte for byte with a separate
renderer using the same precision and settings. The manifest uses the same
keys and sorted-row digest as [run.py](run.py). Repeated `--case` patterns
select subsets. By default the runner renders sequentially with a 180-second
timeout per frame. Adjust `--jobs` and `--timeout` if necessary.

The runner rejects invalid PFM dimensions, nonfinite samples and black frames.
To detect a blank or obstructed view it also requires the central half of
each axis to contain varying RGB values with at least one eighth of the
pixels lit. A correct reference comparison remains the stronger check.

When measuring coverage, configure the renderer's profiler before running.
For example, a [native coverage build](native/README.md) accepts
`PBRT_COVERAGE="$work/production.raw"` in the environment. Use a fresh profile
to measure this workload alone. Merge it with the baseline only for the
same instrumented build. Run the asset, cache and manifest tests offline
without a scene checkout or renderer.

```bash
python3 -B tools/coverage/test_production.py
python3 -B tools/coverage/test_fetch_production.py
```
