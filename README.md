# pbrt-ports

Ports and optimized implementations of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools.

## Ports & Upstream Reference

| Directory | Language / Runtime | Summary | Docs |
|---|---|---|---|
| [`v4/`](v4/) | **C++ (`mmp/pbrt-v4`)** | Upstream reference implementation (`git submodule`, pinned commit) | [v4/README.md](https://github.com/mmp/pbrt-v4) |
| [`cs/`](cs/) | **C# (.NET 11 / C# 15)** | C# CPU & Wavefront port | [cs/README.md](cs/README.md) |
| [`v4o/`](v4o/) | **C++20 (Clang ThinLTO)** | Optimized standalone C++20 fork | [v4o/README.md](v4o/README.md) |
| [`c/`](c/) | **Zero-CRT C23 (Clang 23 ThinLTO)** | Zero-dependency (`NeededLibraries: []`) standalone C23 port | [c/README.md](c/README.md) |
| [`ll/`](ll/) | **Pure Zero-CRT LLVM IR (`lml`)** | Zero-dependency (`NeededLibraries: []`) LLVM IR port | [ll/README.md](ll/README.md) |

## Quick Build & Test

### C# (.NET 11)
```sh
cd cs
dotnet test Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

### Optimized C++20 (`v4o/`)
```sh
cmake -S v4o -B v4o/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
ninja -C v4o/build pbrt imgtool pbrt_test
ctest --test-dir v4o/build -R pbrt_unit_test --output-on-failure
```

### Zero-CRT C23 (Linux x86-64, Clang 23+)
```sh
cd c
python3 tools/gen_tables.py ../v4o/src/pbrt/util  # generates gitignored #embed LUTs
make -j gen-rgb2spec                              # generates 4x 64^3 RGB2Spec tables
make -j apps test check-zero-crt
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

## 5-Way Benchmark

Linux x86-64 (i9-12900K, 16 threads, `performance` mode), 19 scenes from [`mmp/pbrt-v4-scenes`](https://github.com/mmp/pbrt-v4-scenes), median of 3 runs after 1-spp warmup.

### Binary Size & Dependencies

| Engine | `pbrt` | `imgtool` | Dependencies |
|---|---:|---:|---|
| **`pbrt-v4`** *(baseline)* | `51.1 MB` | `50.8 MB` | 11 `.so` libs (`libc`, `libOpenEXR`, …) |
| **`cs/`** (.NET 11) | 50.5 MB (+ .NET 11) | 50.9 MB (+ .NET 11) | .NET 11 runtime |
| **`v4o/`** (Clang 23 ThinLTO) | 52.3 MB | 42.0 MB | 11 `.so` libs (`libc`, `libOpenEXR`, …) |
| **`c/`** (Zero-CRT C23, Clang 23) | 44.1 MB | 0.79 MB | **`[]` (Zero-CRT)** |
| **`ll/`** (Zero-CRT LLVM 23) | **43.5 MB** | **0.69 MB** | **`[]` (Zero-CRT)** |

### Scene Results

Each cell shows **Total time** (ratio vs `pbrt-v4`, lower is faster) / **Render-only time** / **Peak RSS (MB)**.

<table>
  <thead>
    <tr>
      <th align="left">Scene</th>
      <th align="right"><code>pbrt-v4</code> <em>(baseline)</em></th>
      <th align="right"><code>cs/</code></th>
      <th align="right"><code>v4o/</code></th>
      <th align="right"><code>c/</code></th>
      <th align="right"><code>ll/</code></th>
      <th align="left">Diff vs <code>v4</code> (Δ / FLIP)</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td rowspan="3"><code>barcelona-pavilion</code> day<br><sub>1600×850, 32 spp, <code>path</code></sub></td>
      <td align="right"><code>23.96s</code></td>
      <td align="right">17.92s (0.75×)</td>
      <td align="right">11.25s (0.47×)</td>
      <td align="right">10.48s (0.44×)</td>
      <td align="right"><strong>9.47s (0.40×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.02% / 0.034<br><code>v4o</code> +0.02% / 0.034<br><code>c</code> +0.01% / 0.037<br><code>ll</code> -0.01% / 0.040</td>
    </tr>
    <tr>
      <td align="right"><sub><code>21.39s</code></sub></td>
      <td align="right"><sub>15.00s (0.70×)</sub></td>
      <td align="right"><sub>9.61s (0.45×)</sub></td>
      <td align="right"><sub>9.32s (0.44×)</sub></td>
      <td align="right"><sub><strong>8.35s (0.39×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,154 MB</code></sub></td>
      <td align="right"><sub>2,380 MB</sub></td>
      <td align="right"><sub>1,760 MB</sub></td>
      <td align="right"><sub>1,450 MB</sub></td>
      <td align="right"><sub><strong>1,167 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>barcelona-pavilion</code> night<br><sub>1600×850, 16 spp, <code>bdpt</code></sub></td>
      <td align="right"><code>33.85s</code></td>
      <td align="right">26.30s (0.78×)</td>
      <td align="right">14.64s (0.43×)</td>
      <td align="right">15.11s (0.45×)</td>
      <td align="right"><strong>12.88s (0.38×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.25% / 0.048<br><code>v4o</code> +0.05% / 0.038<br><code>c</code> +0.08% / 0.038<br><code>ll</code> -0.11% / 0.066</td>
    </tr>
    <tr>
      <td align="right"><sub><code>30.94s</code></sub></td>
      <td align="right"><sub>23.10s (0.75×)</sub></td>
      <td align="right"><sub>12.90s (0.42×)</sub></td>
      <td align="right"><sub>13.69s (0.44×)</sub></td>
      <td align="right"><sub><strong>11.82s (0.38×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,208 MB</code></sub></td>
      <td align="right"><sub>2,439 MB</sub></td>
      <td align="right"><sub>1,763 MB</sub></td>
      <td align="right"><sub>1,452 MB</sub></td>
      <td align="right"><sub><strong>1,181 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bistro</code> vespa<br><sub>1920×1080, 8 spp, <code>volpath</code></sub></td>
      <td align="right"><code>18.38s</code></td>
      <td align="right">12.11s (0.66×)</td>
      <td align="right">7.47s (0.41×)</td>
      <td align="right">6.63s (0.36×)</td>
      <td align="right"><strong>5.84s (0.32×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.06% / 0.199<br><code>v4o</code> -0.06% / 0.198<br><code>c</code> -0.01% / 0.153<br><code>ll</code> +0.05% / 0.244</td>
    </tr>
    <tr>
      <td align="right"><sub><code>13.97s</code></sub></td>
      <td align="right"><sub>7.95s (0.57×)</sub></td>
      <td align="right"><sub>5.49s (0.39×)</sub></td>
      <td align="right"><sub>5.13s (0.37×)</sub></td>
      <td align="right"><sub><strong>4.45s (0.32×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>4,642 MB</code></sub></td>
      <td align="right"><sub>5,270 MB</sub></td>
      <td align="right"><sub><strong>4,235 MB</strong></sub></td>
      <td align="right"><sub>4,558 MB</sub></td>
      <td align="right"><sub>4,329 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bmw-m6</code><br><sub>1400×1000, 64 spp, <code>volpath</code></sub></td>
      <td align="right"><code>30.12s</code></td>
      <td align="right">26.23s (0.87×)</td>
      <td align="right">15.30s (0.51×)</td>
      <td align="right">14.39s (0.48×)</td>
      <td align="right"><strong>13.03s (0.43×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.03% / 0.040<br><code>v4o</code> +0.01% / 0.040<br><code>c</code> -0.13% / 0.039<br><code>ll</code> +0.03% / 0.041</td>
    </tr>
    <tr>
      <td align="right"><sub><code>29.66s</code></sub></td>
      <td align="right"><sub>25.36s (0.86×)</sub></td>
      <td align="right"><sub>14.78s (0.50×)</sub></td>
      <td align="right"><sub>13.97s (0.47×)</sub></td>
      <td align="right"><sub><strong>12.81s (0.43×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>458 MB</code></sub></td>
      <td align="right"><sub>479 MB</sub></td>
      <td align="right"><sub>440 MB</sub></td>
      <td align="right"><sub><strong>320 MB</strong></sub></td>
      <td align="right"><sub>331 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bunny-cloud</code><br><sub>1920×1080, 16 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>27.65s</code></td>
      <td align="right">16.42s (0.59×)</td>
      <td align="right">11.76s (0.43×)</td>
      <td align="right">10.07s (0.36×)</td>
      <td align="right"><strong>8.98s (0.32×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.090<br><code>v4o</code> +0.00% / 0.087<br><code>c</code> -0.08% / 0.114<br><code>ll</code> -0.08% / 0.118</td>
    </tr>
    <tr>
      <td align="right"><sub><code>26.98s</code></sub></td>
      <td align="right"><sub>15.64s (0.58×)</sub></td>
      <td align="right"><sub>11.03s (0.41×)</sub></td>
      <td align="right"><sub>9.42s (0.35×)</sub></td>
      <td align="right"><sub><strong>8.43s (0.31×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>494 MB</code></sub></td>
      <td align="right"><sub>598 MB</sub></td>
      <td align="right"><sub>562 MB</sub></td>
      <td align="right"><sub>431 MB</sub></td>
      <td align="right"><sub><strong>403 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>bunny-fur</code><br><sub>1200×900, 8 spp, 1.51M curves, <code>volpath</code></sub></td>
      <td align="right"><code>63.65s</code></td>
      <td align="right">15.49s (0.24×)</td>
      <td align="right">12.24s (0.19×)</td>
      <td align="right">11.30s (0.18×)</td>
      <td align="right"><strong>10.86s (0.17×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.07% / 0.128<br><code>v4o</code> +0.16% / 0.127<br><code>c</code> -0.01% / 0.147<br><code>ll</code> +0.06% / 0.144</td>
    </tr>
    <tr>
      <td align="right"><sub><code>54.42s</code></sub></td>
      <td align="right"><sub>10.58s (0.19×)</sub></td>
      <td align="right"><sub>9.28s (0.17×)</sub></td>
      <td align="right"><sub><strong>8.74s (0.16×)</strong></sub></td>
      <td align="right"><sub>8.97s (0.16×)</sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>4,978 MB</code></sub></td>
      <td align="right"><sub>2,836 MB</sub></td>
      <td align="right"><sub>2,567 MB</sub></td>
      <td align="right"><sub>2,458 MB</sub></td>
      <td align="right"><sub><strong>2,343 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>disney-cloud</code><br><sub>1280×720, 8 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>23.14s</code></td>
      <td align="right">8.99s (0.39×)</td>
      <td align="right">7.71s (0.33×)</td>
      <td align="right">6.34s (0.27×)</td>
      <td align="right"><strong>5.46s (0.24×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.03% / 0.064<br><code>v4o</code> -0.04% / 0.063<br><code>c</code> +0.14% / 0.121<br><code>ll</code> -0.11% / 0.153</td>
    </tr>
    <tr>
      <td align="right"><sub><code>22.78s</code></sub></td>
      <td align="right"><sub>8.35s (0.37×)</sub></td>
      <td align="right"><sub>7.33s (0.32×)</sub></td>
      <td align="right"><sub>6.08s (0.27×)</sub></td>
      <td align="right"><sub><strong>5.23s (0.23×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>203 MB</code></sub></td>
      <td align="right"><sub>298 MB</sub></td>
      <td align="right"><sub>203 MB</sub></td>
      <td align="right"><sub>157 MB</sub></td>
      <td align="right"><sub><strong>141 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>explosion</code><br><sub>1300×1800, 32 spp, NanoVDB, <code>volpath</code></sub></td>
      <td align="right"><code>35.16s</code></td>
      <td align="right">18.61s (0.53×)</td>
      <td align="right">12.56s (0.36×)</td>
      <td align="right">13.16s (0.37×)</td>
      <td align="right"><strong>9.14s (0.26×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.11% / 0.063<br><code>v4o</code> -0.12% / 0.063<br><code>c</code> -0.12% / 0.103<br><code>ll</code> -0.17% / 0.110</td>
    </tr>
    <tr>
      <td align="right"><sub><code>34.83s</code></sub></td>
      <td align="right"><sub>17.95s (0.52×)</sub></td>
      <td align="right"><sub>12.26s (0.35×)</sub></td>
      <td align="right"><sub>12.80s (0.37×)</sub></td>
      <td align="right"><sub><strong>8.80s (0.25×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>386 MB</code></sub></td>
      <td align="right"><sub>497 MB</sub></td>
      <td align="right"><sub>466 MB</sub></td>
      <td align="right"><sub>328 MB</sub></td>
      <td align="right"><sub><strong>320 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>ganesha</code><br><sub>1440×1440, 64 spp, <code>volpath</code></sub></td>
      <td align="right"><code>38.50s</code></td>
      <td align="right">28.19s (0.73×)</td>
      <td align="right">19.02s (0.49×)</td>
      <td align="right">17.21s (0.45×)</td>
      <td align="right"><strong>14.34s (0.37×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.015<br><code>v4o</code> +0.00% / 0.015<br><code>c</code> -0.01% / 0.039<br><code>ll</code> +0.00% / 0.048</td>
    </tr>
    <tr>
      <td align="right"><sub><code>35.73s</code></sub></td>
      <td align="right"><sub>25.89s (0.72×)</sub></td>
      <td align="right"><sub>16.79s (0.47×)</sub></td>
      <td align="right"><sub>16.09s (0.45×)</sub></td>
      <td align="right"><sub><strong>13.49s (0.38×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,326 MB</code></sub></td>
      <td align="right"><sub>920 MB</sub></td>
      <td align="right"><sub>918 MB</sub></td>
      <td align="right"><sub>901 MB</sub></td>
      <td align="right"><sub><strong>645 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>hair</code> blonde<br><sub>1024×1024, 2 spp, 3.29M curves, <code>volpath</code></sub></td>
      <td align="right"><code>32.20s</code></td>
      <td align="right">12.72s (0.40×)</td>
      <td align="right">8.06s (0.25×)</td>
      <td align="right">7.22s (0.22×)</td>
      <td align="right"><strong>6.35s (0.20×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.13% / 0.221<br><code>v4o</code> -0.13% / 0.221<br><code>c</code> -0.07% / 0.237<br><code>ll</code> -0.02% / 0.237</td>
    </tr>
    <tr>
      <td align="right"><sub><code>16.25s</code></sub></td>
      <td align="right"><sub>3.52s (0.22×)</sub></td>
      <td align="right"><sub>3.07s (0.19×)</sub></td>
      <td align="right"><sub>2.85s (0.18×)</sub></td>
      <td align="right"><sub><strong>2.75s (0.17×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>11,583 MB</code></sub></td>
      <td align="right"><sub>5,192 MB</sub></td>
      <td align="right"><sub><strong>4,317 MB</strong></sub></td>
      <td align="right"><sub>4,909 MB</sub></td>
      <td align="right"><sub>5,050 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>head</code><br><sub>960×594, 128 spp, BSSRDF, <code>volpath</code></sub></td>
      <td align="right"><code>25.16s</code></td>
      <td align="right">18.04s (0.72×)</td>
      <td align="right">11.55s (0.46×)</td>
      <td align="right">13.95s (0.55×)</td>
      <td align="right"><strong>10.70s (0.43×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.011<br><code>v4o</code> +0.00% / 0.011<br><code>c</code> +0.00% / 0.042<br><code>ll</code> +0.02% / 0.039</td>
    </tr>
    <tr>
      <td align="right"><sub><code>24.84s</code></sub></td>
      <td align="right"><sub>17.44s (0.70×)</sub></td>
      <td align="right"><sub>11.31s (0.46×)</sub></td>
      <td align="right"><sub>13.67s (0.55×)</sub></td>
      <td align="right"><sub><strong>10.48s (0.42×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>341 MB</code></sub></td>
      <td align="right"><sub>452 MB</sub></td>
      <td align="right"><sub>355 MB</sub></td>
      <td align="right"><sub>206 MB</sub></td>
      <td align="right"><sub><strong>205 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>kroken</code><br><sub>1500×1500, 4 spp, 288M displaced, <code>volpath</code></sub></td>
      <td align="right"><code>71.29s</code></td>
      <td align="right">44.91s (0.63×)</td>
      <td align="right">35.05s (0.49×)</td>
      <td align="right">28.18s (0.40×)</td>
      <td align="right"><strong>23.70s (0.33×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.03% / 0.236<br><code>v4o</code> +0.02% / 0.233<br><code>c</code> +0.15% / 0.233<br><code>ll</code> +0.30% / 0.343</td>
    </tr>
    <tr>
      <td align="right"><sub><code>15.32s</code></sub></td>
      <td align="right"><sub>8.02s (0.52×)</sub></td>
      <td align="right"><sub>6.14s (0.40×)</sub></td>
      <td align="right"><sub>5.94s (0.39×)</sub></td>
      <td align="right"><sub><strong>4.62s (0.30×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>69,895 MB</code></sub></td>
      <td align="right"><sub><strong>30,525 MB</strong></sub></td>
      <td align="right"><sub>34,100 MB</sub></td>
      <td align="right"><sub>32,856 MB</sub></td>
      <td align="right"><sub>31,455 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>landscape</code><br><sub>3840×2160, 2 spp, 27.9M tris, <code>volpath</code></sub></td>
      <td align="right"><code>37.81s</code></td>
      <td align="right">25.87s (0.68×)</td>
      <td align="right">15.93s (0.42×)</td>
      <td align="right">14.20s (0.38×)</td>
      <td align="right"><strong>12.57s (0.33×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.01% / 0.046<br><code>v4o</code> -0.02% / 0.046<br><code>c</code> +0.19% / 0.057<br><code>ll</code> +0.14% / 0.067</td>
    </tr>
    <tr>
      <td align="right"><sub><code>31.35s</code></sub></td>
      <td align="right"><sub>14.10s (0.45×)</sub></td>
      <td align="right"><sub>10.64s (0.34×)</sub></td>
      <td align="right"><sub>10.66s (0.34×)</sub></td>
      <td align="right"><sub><strong>9.46s (0.30×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>7,562 MB</code></sub></td>
      <td align="right"><sub>6,240 MB</sub></td>
      <td align="right"><sub>6,168 MB</sub></td>
      <td align="right"><sub>5,776 MB</sub></td>
      <td align="right"><sub><strong>5,238 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sanmiguel</code><br><sub>724×1192, 16 spp, <code>volpath</code></sub></td>
      <td align="right"><code>23.23s</code></td>
      <td align="right">16.00s (0.69×)</td>
      <td align="right">9.88s (0.43×)</td>
      <td align="right">10.02s (0.43×)</td>
      <td align="right"><strong>8.25s (0.36×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.026<br><code>v4o</code> +0.00% / 0.026<br><code>c</code> +0.09% / 0.076<br><code>ll</code> -0.12% / 0.086</td>
    </tr>
    <tr>
      <td align="right"><sub><code>21.73s</code></sub></td>
      <td align="right"><sub>12.81s (0.59×)</sub></td>
      <td align="right"><sub>8.59s (0.40×)</sub></td>
      <td align="right"><sub>8.95s (0.41×)</sub></td>
      <td align="right"><sub><strong>7.52s (0.35×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,808 MB</code></sub></td>
      <td align="right"><sub>2,721 MB</sub></td>
      <td align="right"><sub>1,497 MB</sub></td>
      <td align="right"><sub>1,404 MB</sub></td>
      <td align="right"><sub><strong>1,227 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sportscar</code><br><sub>1920×1080, 32 spp, bilinear, <code>volpath</code></sub></td>
      <td align="right"><code>26.52s</code></td>
      <td align="right">26.03s (0.98×)</td>
      <td align="right">17.25s (0.65×)</td>
      <td align="right">23.57s (0.89×)</td>
      <td align="right"><strong>11.72s (0.44×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.002<br><code>v4o</code> +0.00% / 0.002<br><code>c</code> +0.00% / 0.047<br><code>ll</code> +0.05% / 0.049</td>
    </tr>
    <tr>
      <td align="right"><sub><code>25.11s</code></sub></td>
      <td align="right"><sub>21.96s (0.87×)</sub></td>
      <td align="right"><sub>16.19s (0.64×)</sub></td>
      <td align="right"><sub>22.90s (0.91×)</sub></td>
      <td align="right"><sub><strong>11.13s (0.44×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,299 MB</code></sub></td>
      <td align="right"><sub>945 MB</sub></td>
      <td align="right"><sub>1,229 MB</sub></td>
      <td align="right"><sub><strong>879 MB</strong></sub></td>
      <td align="right"><sub>1,013 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>sssdragon</code><br><sub>1366×1024, 16 spp, BSSRDF, <code>volpath</code></sub></td>
      <td align="right"><code>20.39s</code></td>
      <td align="right">15.19s (0.74×)</td>
      <td align="right">9.51s (0.47×)</td>
      <td align="right">8.22s (0.40×)</td>
      <td align="right"><strong>7.32s (0.36×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.01% / 0.190<br><code>v4o</code> +0.02% / 0.189<br><code>c</code> -0.15% / 0.245<br><code>ll</code> +0.00% / 0.243</td>
    </tr>
    <tr>
      <td align="right"><sub><code>17.20s</code></sub></td>
      <td align="right"><sub>10.54s (0.61×)</sub></td>
      <td align="right"><sub>7.09s (0.41×)</sub></td>
      <td align="right"><sub>7.04s (0.41×)</sub></td>
      <td align="right"><sub><strong>6.23s (0.36×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>2,039 MB</code></sub></td>
      <td align="right"><sub>1,082 MB</sub></td>
      <td align="right"><sub>1,229 MB</sub></td>
      <td align="right"><sub>1,220 MB</sub></td>
      <td align="right"><sub><strong>922 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>transparent-machines</code><br><sub>1920×840, 16 spp, dielectric, <code>volpath</code></sub></td>
      <td align="right"><code>22.60s</code></td>
      <td align="right">14.02s (0.62×)</td>
      <td align="right">9.72s (0.43×)</td>
      <td align="right">9.00s (0.40×)</td>
      <td align="right"><strong>8.32s (0.37×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.00% / 0.056<br><code>v4o</code> -0.01% / 0.053<br><code>c</code> +0.02% / 0.109<br><code>ll</code> -0.01% / 0.110</td>
    </tr>
    <tr>
      <td align="right"><sub><code>21.81s</code></sub></td>
      <td align="right"><sub>12.74s (0.58×)</sub></td>
      <td align="right"><sub>8.98s (0.41×)</sub></td>
      <td align="right"><sub>8.58s (0.39×)</sub></td>
      <td align="right"><sub><strong>8.03s (0.37×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>625 MB</code></sub></td>
      <td align="right"><sub>557 MB</sub></td>
      <td align="right"><sub>619 MB</sub></td>
      <td align="right"><sub><strong>425 MB</strong></sub></td>
      <td align="right"><sub>434 MB</sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>villa</code> daylight<br><sub>1800×870, 32 spp, <code>volpath</code></sub></td>
      <td align="right"><code>25.31s</code></td>
      <td align="right">18.94s (0.75×)</td>
      <td align="right">11.56s (0.46×)</td>
      <td align="right">11.50s (0.45×)</td>
      <td align="right"><strong>10.39s (0.41×)</strong></td>
      <td rowspan="3"><code>cs</code> +0.09% / 0.288<br><code>v4o</code> +0.06% / 0.289<br><code>c</code> -0.02% / 0.282<br><code>ll</code> -0.08% / 0.307</td>
    </tr>
    <tr>
      <td align="right"><sub><code>23.89s</code></sub></td>
      <td align="right"><sub>16.87s (0.71×)</sub></td>
      <td align="right"><sub>10.51s (0.44×)</sub></td>
      <td align="right"><sub>10.60s (0.44×)</sub></td>
      <td align="right"><sub><strong>9.65s (0.40×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,060 MB</code></sub></td>
      <td align="right"><sub>1,431 MB</sub></td>
      <td align="right"><sub>1,049 MB</sub></td>
      <td align="right"><sub>754 MB</sub></td>
      <td align="right"><sub><strong>686 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><code>zero-day</code><br><sub>1920×840, 16 spp, <code>volpath</code></sub></td>
      <td align="right"><code>23.70s</code></td>
      <td align="right">17.95s (0.76×)</td>
      <td align="right">11.16s (0.47×)</td>
      <td align="right">10.24s (0.43×)</td>
      <td align="right"><strong>8.54s (0.36×)</strong></td>
      <td rowspan="3"><code>cs</code> -0.23% / 0.206<br><code>v4o</code> +0.00% / 0.211<br><code>c</code> -0.35% / 0.200<br><code>ll</code> +0.04% / 0.221</td>
    </tr>
    <tr>
      <td align="right"><sub><code>21.66s</code></sub></td>
      <td align="right"><sub>14.41s (0.67×)</sub></td>
      <td align="right"><sub>9.66s (0.45×)</sub></td>
      <td align="right"><sub>9.09s (0.42×)</sub></td>
      <td align="right"><sub><strong>7.66s (0.35×)</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1,678 MB</code></sub></td>
      <td align="right"><sub>2,370 MB</sub></td>
      <td align="right"><sub>1,579 MB</sub></td>
      <td align="right"><sub>1,450 MB</sub></td>
      <td align="right"><sub><strong>1,214 MB</strong></sub></td>
    </tr>
    <tr>
      <td rowspan="3"><strong>Geomean</strong><br><sub>19 scenes</sub></td>
      <td align="right"><code>1.00×</code></td>
      <td align="right">0.63×</td>
      <td align="right">0.42×</td>
      <td align="right">0.40×</td>
      <td align="right"><strong>0.33×</strong></td>
      <td rowspan="3"><code>cs</code> &lt; <code>v4</code>: 19/19 (RSS 1/19)<br><code>v4o</code> &lt; <code>v4</code>: 19/19 (RSS 2/19)<br><code>c</code> &lt; <code>v4</code>: 19/19 (render 1/19, RSS 3/19)<br><code>ll</code> fastest: 19/19 (RSS 13/19)</td>
    </tr>
    <tr>
      <td align="right"><sub><code>1.00×</code></sub></td>
      <td align="right"><sub>0.55×</sub></td>
      <td align="right"><sub>0.39×</sub></td>
      <td align="right"><sub>0.38×</sub></td>
      <td align="right"><sub><strong>0.32×</strong></sub></td>
    </tr>
    <tr>
      <td align="right"><sub><code>1.00×</code></sub></td>
      <td align="right"><sub>0.93×</sub></td>
      <td align="right"><sub>0.81×</sub></td>
      <td align="right"><sub>0.68×</sub></td>
      <td align="right"><sub><strong>0.63×</strong></sub></td>
    </tr>
  </tbody>
</table>

> All four ports produce 0 NaN/Inf across all 19 scenes. `cs/` and `v4o/` match `pbrt-v4`'s sample stream (`|avg Δ| ≤ 0.25%` / `≤ 0.16%`; `v4o/` supports `-DPBRT_CONSERVATIVE_FP=ON` for bit-exact parity). `c/` and `ll/` use independent per-pixel sample streams (`|avg Δ| ≤ 0.35%` / `≤ 0.30%`; `MAE`/`FLIP` converges as $1/\sqrt{N}$).

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](LICENSE.txt) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)).
