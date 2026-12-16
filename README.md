# pbrt-ports

Ports and optimized implementations of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools.

## Ports & Upstream Reference

| Directory | Language / Runtime | Summary | Docs |
|---|---|---|---|
| [`v4/`](v4/) | **C++ (`mmp/pbrt-v4`)** | Upstream reference implementation (`git submodule`, pinned commit) | [v4/README.md](https://github.com/mmp/pbrt-v4) |
| [`cs/`](cs/) | **C# (.NET 11 / C# 15)** | C# CPU & Wavefront port | [cs/README.md](cs/README.md) |
| [`v4o/`](v4o/) | **C++20 (Clang ThinLTO)** | Optimized standalone C++20 fork | [v4o/README.md](v4o/README.md) |
| [`ll/`](ll/) | **Pure Zero-CRT LLVM IR (`lml`)** | Zero-dependency (`NeededLibraries: []`) LLVM IR port | [ll/README.md](ll/README.md) |
| [`c/`](c/) | **Zero-CRT C23 (Clang 23 ThinLTO)** | Zero-dependency (`NeededLibraries: []`) standalone C23 port | [c/README.md](c/README.md) |

## Quick Build & Test

### Optimized C++20 (`v4o/`)
```sh
cmake -S v4o -B v4o/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
ninja -C v4o/build pbrt imgtool pbrt_test
ctest --test-dir v4o/build -R pbrt_unit_test --output-on-failure
```

### C# (.NET 11)
```sh
cd cs
dotnet test Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

### Zero-CRT LLVM IR (Linux x86-64, LLVM 23+ & [`lml`](https://github.com/lml-pkg/lml))
```sh
cd ll
python3 tools/gen_tables.py  # generates gitignored PMJ02/BlueNoise bins from v4/
./tools/gen_rgb2spec.sh      # generates gitignored 64^3 RGB2Spec LUTs (~9s)
lml lint
lml test
lml build
```

### Zero-CRT C23 (Linux x86-64, Clang 23+)
```sh
cd c
python3 tools/gen_tables.py ../v4o/src/pbrt/util  # generates gitignored #embed LUTs
make -j gen-rgb2spec                              # generates 4x 64^3 RGB2Spec tables
make -j apps test check-zero-crt
```

## 4-Way Benchmark

Linux x86-64 (i9-12900K, 16 threads, `performance` mode), 19 scenes from [`mmp/pbrt-v4-scenes`](https://github.com/mmp/pbrt-v4-scenes), median of 3 runs after 1-spp warmup.

### Binary Size & Dependencies

| Engine | `pbrt` | `imgtool` | Dependencies |
|---|---:|---:|---|
| **`pbrt-v4`** *(baseline)* | `51.1 MB` | `50.8 MB` | 11 `.so` libs (`libc`, `libOpenEXR`, …) |
| **`cs/`** (.NET 11) | 48.2 MB (+ .NET 11) | 48.5 MB (+ .NET 11) | .NET 11 runtime |
| **`v4o/`** (Clang 23 ThinLTO) | 51.6 MB | 42.1 MB | 11 `.so` libs (`libc`, `libOpenEXR`, …) |
| **`ll/`** (Zero-CRT LLVM 23) | **43.3 MB** | **0.69 MB** | **`[]` (Zero-CRT)** |
| **`c/`** (Zero-CRT C23, Clang 23) | 43.8 MB | 0.76 MB | **`[]` (Zero-CRT)** |

### Scene Results

Each cell shows **Total time** (ratio vs `pbrt-v4`, lower is faster) / **Render-only time** / **Peak RSS (MB)**.

<table>
  <thead>
    <tr>
      <th align="left">Scene</th>
      <th align="right"><code>pbrt-v4</code> <em>(baseline)</em></th>
      <th align="right"><code>cs/</code></th>
      <th align="right"><code>v4o/</code></th>
      <th align="right"><code>ll/</code></th>
      <th align="left">Diff vs <code>v4</code> (Δ / FLIP)</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td rowspan="3"><code>barcelona-pavilion</code> day<br><sub>1600×850, 32 spp, <code>path</code></sub></td>
      <td align="right"><code>23.07s</code></td>
      <td align="right">18.73s (0.81×)</td>
      <td align="right">11.18s (0.48×)</td>
      <td align="right"><strong>10.16s (0.44×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.02% / 0.035<br><code>v4o</code> +0.02% / 0.034<br><code>ll</code> -0.29% / 0.057</td>
    </tr>
    <tr>
      <td align="right"><sub><code>20.45s</code></sub></td>
      <td align="right"><sub>16.05s (0.78×)</sub></td>
      <td align="right"><sub>9.37s (0.46×)</sub></td>
      <td align="right"><sub><strong>8.49s (0.42×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,152 MB</code></sub></td>
      <td align="right"><sub>2,753 MB</sub></td>
      <td align="right"><sub>1,961 MB</sub></td>
      <td align="right"><sub><strong>1,101 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>barcelona-pavilion</code> night<br><sub>1600×850, 16 spp, <code>bdpt</code></sub></td>
      <td align="right"><code>33.27s</code></td>
      <td align="right">25.80s (0.78×)</td>
      <td align="right">14.53s (0.44×)</td>
      <td align="right"><strong>14.00s (0.42×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.57% / 0.052<br><code>v4o</code> -0.22% / 0.042<br><code>ll</code> FLIP 0.075 (MAE 0.023)</td>
    </tr>
    <tr>
      <td align="right"><sub><code>30.22s</code></sub></td>
      <td align="right"><sub>22.94s (0.76×)</sub></td>
      <td align="right"><sub><strong>12.60s (0.42×)</strong></sub></td>
      <td align="right"><sub>12.62s (0.42×)</sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,172 MB</code></sub></td>
      <td align="right"><sub>2,849 MB</sub></td>
      <td align="right"><sub>1,981 MB</sub></td>
      <td align="right"><sub><strong>1,115 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bistro</code> vespa<br><sub>1920×1080, 8 spp, <code>volpath</code></sub></td>
      <td align="right"><code>18.73s</code></td>
      <td align="right">12.48s (0.67×)</td>
      <td align="right">7.84s (0.42×)</td>
      <td align="right"><strong>6.11s (0.33×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.05% / 0.204<br><code>v4o</code> -0.01% / 0.204<br><code>ll</code> -4.03% / 0.278</td>
    </tr>
    <tr>
      <td align="right"><sub><code>14.24s</code></sub></td>
      <td align="right"><sub>8.52s (0.60×)</sub></td>
      <td align="right"><sub>5.55s (0.39×)</sub></td>
      <td align="right"><sub><strong>4.51s (0.32×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>4,645 MB</code></sub></td>
      <td align="right"><sub>5,972 MB</sub></td>
      <td align="right"><sub>4,369 MB</sub></td>
      <td align="right"><sub><strong>3,407 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bmw-m6</code><br><sub>1400×1000, 64 spp, <code>volpath</code></sub></td>
      <td align="right"><code>30.35s</code></td>
      <td align="right">28.14s (0.93×)</td>
      <td align="right">15.01s (0.49×)</td>
      <td align="right"><strong>13.63s (0.45×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.01% / 0.041<br><code>v4o</code> +0.02% / 0.040<br><code>ll</code> -0.87% / 0.045</td>
    </tr>
    <tr>
      <td align="right"><sub><code>29.85s</code></sub></td>
      <td align="right"><sub>27.26s (0.91×)</sub></td>
      <td align="right"><sub>14.55s (0.49×)</sub></td>
      <td align="right"><sub><strong>13.27s (0.44×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>454 MB</code></sub></td>
      <td align="right"><sub>578 MB</sub></td>
      <td align="right"><sub>461 MB</sub></td>
      <td align="right"><sub><strong>331 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bunny-cloud</code><br><sub>1920×1080, 16 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>27.93s</code></td>
      <td align="right">17.57s (0.63×)</td>
      <td align="right">11.61s (0.42×)</td>
      <td align="right"><strong>9.78s (0.35×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.01% / 0.090<br><code>v4o</code> +0.00% / 0.087<br><code>ll</code> +3.39% / 0.177</td>
    </tr>
    <tr>
      <td align="right"><sub><code>27.28s</code></sub></td>
      <td align="right"><sub>16.75s (0.61×)</sub></td>
      <td align="right"><sub>10.87s (0.40×)</sub></td>
      <td align="right"><sub><strong>9.17s (0.34×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>494 MB</code></sub></td>
      <td align="right"><sub>738 MB</sub></td>
      <td align="right"><sub>563 MB</sub></td>
      <td align="right"><sub><strong>410 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bunny-fur</code><br><sub>1200×900, 8 spp, 1.51M curves, <code>volpath</code></sub></td>
      <td align="right"><code>63.80s</code></td>
      <td align="right">20.50s (0.32×)</td>
      <td align="right">16.16s (0.25×)</td>
      <td align="right"><strong>11.74s (0.18×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.01% / 0.128<br><code>v4o</code> +0.04% / 0.127<br><code>ll</code> +0.02% / 0.162</td>
    </tr>
    <tr>
      <td align="right"><sub><code>53.94s</code></sub></td>
      <td align="right"><sub>12.67s (0.23×)</sub></td>
      <td align="right"><sub>9.68s (0.18×)</sub></td>
      <td align="right"><sub><strong>8.58s (0.16×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>4,978 MB</code></sub></td>
      <td align="right"><sub>5,484 MB</sub></td>
      <td align="right"><sub>4,856 MB</sub></td>
      <td align="right"><sub><strong>3,592 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>disney-cloud</code><br><sub>1280×720, 8 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>23.34s</code></td>
      <td align="right">10.47s (0.45×)</td>
      <td align="right">8.18s (0.35×)</td>
      <td align="right"><strong>8.13s (0.35×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.03% / 0.064<br><code>v4o</code> +0.02% / 0.064<br><code>ll</code> +0.05% / 0.153</td>
    </tr>
    <tr>
      <td align="right"><sub><code>22.98s</code></sub></td>
      <td align="right"><sub>9.83s (0.43×)</sub></td>
      <td align="right"><sub><strong>7.77s (0.34×)</strong></sub></td>
      <td align="right"><sub>7.87s (0.34×)</sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>203 MB</code></sub></td>
      <td align="right"><sub>347 MB</sub></td>
      <td align="right"><sub>203 MB</sub></td>
      <td align="right"><sub><strong>141 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>explosion</code><br><sub>1300×1800, 32 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>35.48s</code></td>
      <td align="right">19.11s (0.54×)</td>
      <td align="right">12.28s (0.35×)</td>
      <td align="right"><strong>10.03s (0.28×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.11% / 0.063<br><code>v4o</code> -0.12% / 0.063<br><code>ll</code> -0.55% / 0.150</td>
    </tr>
    <tr>
      <td align="right"><sub><code>35.13s</code></sub></td>
      <td align="right"><sub>18.49s (0.53×)</sub></td>
      <td align="right"><sub>11.96s (0.34×)</sub></td>
      <td align="right"><sub><strong>9.62s (0.27×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>385 MB</code></sub></td>
      <td align="right"><sub>602 MB</sub></td>
      <td align="right"><sub>463 MB</sub></td>
      <td align="right"><sub><strong>319 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>ganesha</code><br><sub>1440×1440, 64 spp, <code>volpath</code></sub></td>
      <td align="right"><code>39.22s</code></td>
      <td align="right">31.60s (0.81×)</td>
      <td align="right">19.31s (0.49×)</td>
      <td align="right"><strong>14.21s (0.36×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.00% / 0.015<br><code>v4o</code> +0.00% / 0.015<br><code>ll</code> -0.01% / 0.052</td>
    </tr>
    <tr>
      <td align="right"><sub><code>36.11s</code></sub></td>
      <td align="right"><sub>29.05s (0.80×)</sub></td>
      <td align="right"><sub>17.23s (0.48×)</sub></td>
      <td align="right"><sub><strong>12.84s (0.36×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,326 MB</code></sub></td>
      <td align="right"><sub>1,385 MB</sub></td>
      <td align="right"><sub>953 MB</sub></td>
      <td align="right"><sub><strong>587 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>hair</code> blonde<br><sub>1024×1024, 2 spp, 3.29M curves, <code>volpath</code></sub></td>
      <td align="right"><code>33.38s</code></td>
      <td align="right">21.69s (0.65×)</td>
      <td align="right">13.44s (0.40×)</td>
      <td align="right"><strong>9.12s (0.27×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.29% / 0.222<br><code>v4o</code> +0.20% / 0.222<br><code>ll</code> -6.85% / 0.291</td>
    </tr>
    <tr>
      <td align="right"><sub><code>16.42s</code></sub></td>
      <td align="right"><sub>4.35s (0.26×)</sub></td>
      <td align="right"><sub>3.36s (0.20×)</sub></td>
      <td align="right"><sub><strong>3.15s (0.19×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>11,583 MB</code></sub></td>
      <td align="right"><sub>11,857 MB</sub></td>
      <td align="right"><sub>8,957 MB</sub></td>
      <td align="right"><sub><strong>7,770 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>head</code><br><sub>960×594, 128 spp, BSSRDF, <code>volpath</code></sub></td>
      <td align="right"><code>25.41s</code></td>
      <td align="right">18.50s (0.73×)</td>
      <td align="right">11.72s (0.46×)</td>
      <td align="right"><strong>7.66s (0.30×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.00% / 0.011<br><code>v4o</code> -0.00% / 0.011<br><code>ll</code> -0.01% / 0.052</td>
    </tr>
    <tr>
      <td align="right"><sub><code>25.12s</code></sub></td>
      <td align="right"><sub>17.95s (0.71×)</sub></td>
      <td align="right"><sub>11.53s (0.46×)</sub></td>
      <td align="right"><sub><strong>7.46s (0.30×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>328 MB</code></sub></td>
      <td align="right"><sub>476 MB</sub></td>
      <td align="right"><sub>362 MB</sub></td>
      <td align="right"><sub><strong>201 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>kroken</code><br><sub>1500×1500, 4 spp, 288M displaced, <code>volpath</code></sub></td>
      <td align="right"><code>75.88s</code></td>
      <td align="right">48.51s (0.64×)</td>
      <td align="right"><strong>36.97s (0.49×)</strong></td>
      <td align="right">44.21s (0.58×)</td>
      <td rowspan="3"><code>cs</code> +0.01% / 0.237<br><code>v4o</code> -0.01% / 0.234<br><code>ll</code> +11.95% / 0.356</td>
    </tr>
    <tr>
      <td align="right"><sub><code>15.49s</code></sub></td>
      <td align="right"><sub>9.51s (0.61×)</sub></td>
      <td align="right"><sub>6.52s (0.42×)</sub></td>
      <td align="right"><sub><strong>4.56s (0.29×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>67,357 MB</code></sub></td>
      <td align="right"><sub>31,852 MB</sub></td>
      <td align="right"><sub>39,482 MB</sub></td>
      <td align="right"><sub><strong>31,395 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>landscape</code><br><sub>3840×2160, 2 spp, 27.9M tris, <code>volpath</code></sub></td>
      <td align="right"><code>38.63s</code></td>
      <td align="right">27.03s (0.70×)</td>
      <td align="right"><strong>16.25s (0.42×)</strong></td>
      <td align="right">16.79s (0.43×)</td>
      <td rowspan="3"><code>cs</code> -0.00% / 0.048<br><code>v4o</code> -0.01% / 0.048<br><code>ll</code> +15.70% / 0.280</td>
    </tr>
    <tr>
      <td align="right"><sub><code>32.02s</code></sub></td>
      <td align="right"><sub>16.43s (0.51×)</sub></td>
      <td align="right"><sub>10.86s (0.34×)</sub></td>
      <td align="right"><sub><strong>10.00s (0.31×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>7,628 MB</code></sub></td>
      <td align="right"><sub>8,093 MB</sub></td>
      <td align="right"><sub>7,313 MB</sub></td>
      <td align="right"><sub><strong>5,032 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sanmiguel</code><br><sub>724×1192, 16 spp, <code>volpath</code></sub></td>
      <td align="right"><code>23.52s</code></td>
      <td align="right">18.64s (0.79×)</td>
      <td align="right">10.36s (0.44×)</td>
      <td align="right"><strong>8.53s (0.36×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.026<br><code>v4o</code> +0.01% / 0.023<br><code>ll</code> +0.57% / 0.129</td>
    </tr>
    <tr>
      <td align="right"><sub><code>22.09s</code></sub></td>
      <td align="right"><sub>15.12s (0.68×)</sub></td>
      <td align="right"><sub>8.89s (0.40×)</sub></td>
      <td align="right"><sub><strong>7.46s (0.34×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,799 MB</code></sub></td>
      <td align="right"><sub>2,898 MB</sub></td>
      <td align="right"><sub>1,907 MB</sub></td>
      <td align="right"><sub><strong>1,066 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sportscar</code><br><sub>1920×1080, 32 spp, bilinear, <code>volpath</code></sub></td>
      <td align="right"><code>26.59s</code></td>
      <td align="right">27.71s (1.04×)</td>
      <td align="right">15.66s (0.59×)</td>
      <td align="right"><strong>12.21s (0.46×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.002<br><code>v4o</code> -0.00% / 0.002<br><code>ll</code> +0.27% / 0.082</td>
    </tr>
    <tr>
      <td align="right"><sub><code>25.20s</code></sub></td>
      <td align="right"><sub>23.48s (0.93×)</sub></td>
      <td align="right"><sub>14.59s (0.58×)</sub></td>
      <td align="right"><sub><strong>10.73s (0.43×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,294 MB</code></sub></td>
      <td align="right"><sub>1,229 MB</sub></td>
      <td align="right"><sub>1,254 MB</sub></td>
      <td align="right"><sub><strong>949 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sssdragon</code><br><sub>1366×1024, 16 spp, BSSRDF, <code>volpath</code></sub></td>
      <td align="right"><code>20.53s</code></td>
      <td align="right">15.42s (0.75×)</td>
      <td align="right">9.44s (0.46×)</td>
      <td align="right"><strong>7.82s (0.38×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.01% / 0.191<br><code>v4o</code> -0.00% / 0.189<br><code>ll</code> -1.89% / 0.286</td>
    </tr>
    <tr>
      <td align="right"><sub><code>17.36s</code></sub></td>
      <td align="right"><sub>10.76s (0.62×)</sub></td>
      <td align="right"><sub>7.09s (0.41×)</sub></td>
      <td align="right"><sub><strong>5.98s (0.34×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,039 MB</code></sub></td>
      <td align="right"><sub>1,433 MB</sub></td>
      <td align="right"><sub>1,307 MB</sub></td>
      <td align="right"><sub><strong>879 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>transparent-machines</code><br><sub>1920×840, 16 spp, dielectric, <code>volpath</code></sub></td>
      <td align="right"><code>22.82s</code></td>
      <td align="right">14.66s (0.64×)</td>
      <td align="right">9.97s (0.44×)</td>
      <td align="right"><strong>7.78s (0.34×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.00% / 0.056<br><code>v4o</code> -0.01% / 0.053<br><code>ll</code> +0.92% / 0.145</td>
    </tr>
    <tr>
      <td align="right"><sub><code>22.13s</code></sub></td>
      <td align="right"><sub>13.59s (0.61×)</sub></td>
      <td align="right"><sub>9.36s (0.42×)</sub></td>
      <td align="right"><sub><strong>7.24s (0.33×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>621 MB</code></sub></td>
      <td align="right"><sub>733 MB</sub></td>
      <td align="right"><sub>663 MB</sub></td>
      <td align="right"><sub><strong>433 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>villa</code> daylight<br><sub>1800×870, 32 spp, <code>volpath</code></sub></td>
      <td align="right"><code>25.24s</code></td>
      <td align="right">20.98s (0.83×)</td>
      <td align="right">12.75s (0.51×)</td>
      <td align="right"><strong>11.19s (0.44×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.10% / 0.288<br><code>v4o</code> +0.08% / 0.289<br><code>ll</code> -1.96% / 0.303</td>
    </tr>
    <tr>
      <td align="right"><sub><code>23.89s</code></sub></td>
      <td align="right"><sub>18.96s (0.79×)</sub></td>
      <td align="right"><sub>11.55s (0.48×)</sub></td>
      <td align="right"><sub><strong>10.16s (0.43×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,064 MB</code></sub></td>
      <td align="right"><sub>1,670 MB</sub></td>
      <td align="right"><sub>1,141 MB</sub></td>
      <td align="right"><sub><strong>647 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>zero-day</code><br><sub>1920×840, 16 spp, <code>volpath</code></sub></td>
      <td align="right"><code>23.97s</code></td>
      <td align="right">19.71s (0.82×)</td>
      <td align="right">11.90s (0.50×)</td>
      <td align="right"><strong>7.93s (0.33×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.14% / 0.207<br><code>v4o</code> -0.03% / 0.211<br><code>ll</code> +1.56% / 0.230</td>
    </tr>
    <tr>
      <td align="right"><sub><code>21.93s</code></sub></td>
      <td align="right"><sub>16.36s (0.75×)</sub></td>
      <td align="right"><sub>10.24s (0.47×)</sub></td>
      <td align="right"><sub><strong>6.57s (0.30×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,645 MB</code></sub></td>
      <td align="right"><sub>2,533 MB</sub></td>
      <td align="right"><sub>1,740 MB</sub></td>
      <td align="right"><sub><strong>905 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><strong>Geomean</strong><br><sub>19 scenes</sub></td>
      <td align="right"><code>1.00×</code></td>
      <td align="right">0.69×</td>
      <td align="right">0.44×</td>
      <td align="right"><strong>0.36×</strong></td>
      <td rowspan="3"><code>cs</code> &lt; <code>v4</code>: 18/19 (render 19/19)<br><code>v4o</code> &lt; <code>v4</code>: 19/19<br><code>ll</code> fastest: 17/19 (RSS 19/19)</td>
    </tr>
    <tr>
      <td align="right"><sub><code>1.00×</code></sub></td>
      <td align="right"><sub>0.61×</sub></td>
      <td align="right"><sub>0.39×</sub></td>
      <td align="right"><sub><strong>0.32×</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1.00×</code></sub></td>
      <td align="right"><sub>1.19×</sub></td>
      <td align="right"><sub>0.94×</sub></td>
      <td align="right"><sub><strong>0.62×</strong></sub></td>
    </tr>
  </tbody>
</table>

> `cs/` and `v4o/` match `pbrt-v4`'s sample stream (`|avg Δ| ≤ 0.57%` / `≤ 0.22%`; `v4o/` supports `-DPBRT_CONSERVATIVE_FP=ON` for bit-exact parity). `ll/` uses an independent per-pixel sample stream (`MAE`/`FLIP` converges as $1/\sqrt{N}$).

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](LICENSE.txt) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)).
