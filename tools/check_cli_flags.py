#!/usr/bin/env python3
"""Regression checks for CLI flags, CSV bounds, --disable-image-textures,
--display-server (tev TCP loopback), and unknown/unsupported flag handling."""

import argparse
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading


BASE_SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" {w} "integer yresolution" {h}
LookAt 0 0 -4  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" {spp}
Integrator "path" "integer maxdepth" 2
WorldBegin
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "sphere" "float radius" 1
'''

MIRROR_SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 16
LookAt 0 0 -3  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" 4
Integrator "path" "integer maxdepth" 2
WorldBegin
LightSource "infinite" "rgb L" [0.2 0.2 0.2]
AttributeBegin
  AreaLightSource "diffuse" "rgb L" [10 10 10]
  Shape "sphere" "float radius" 0.3
AttributeEnd
Material "conductor" "rgb eta" [0.2 0.2 0.2] "rgb k" [3.0 3.0 3.0] "float roughness" 0.0
Shape "trianglemesh" "point3 P" [-3 -3 1  3 -3 1  3 3 1  -3 3 1] "integer indices" [0 1 2 0 2 3]
'''


def read_pfm(path):
    magic, size, scale, data = path.read_bytes().split(b'\n', 3)
    assert magic == b'PF', magic
    w, h = map(int, size.split())
    assert float(scale) < 0, scale
    vals = struct.unpack(f'<{w * h * 3}f', data)
    return w, h, vals


def write_checker_pfm(path, w=4, h=4):
    vals = []
    for y in range(h):
        for x in range(w):
            v = 0.9 if (x + y) & 1 else 0.1
            vals.extend([v, 0.5, 1.0 - v])
    hdr = f'PF\n{w} {h}\n-1.0\n'.encode('ascii')
    path.write_bytes(hdr + struct.pack(f'<{len(vals)}f', *vals))


def recv_exact(conn, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            raise EOFError(f'expected {n} bytes, got {len(buf)}')
        buf.extend(chunk)
    return bytes(buf)


def run_tev_server(expect_w, expect_h, result):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', 0))
    srv.listen(1)
    srv.settimeout(15.0)
    result['port'] = srv.getsockname()[1]
    result['ready'].set()
    try:
        conn, _ = srv.accept()
        conn.settimeout(10.0)
        packets = []
        while True:
            hdr = conn.recv(4)
            if not hdr:
                break
            while len(hdr) < 4:
                more = conn.recv(4 - len(hdr))
                if not more:
                    raise EOFError('truncated packet length')
                hdr += more
            total_len, = struct.unpack('<I', hdr)
            assert total_len >= 5, f'bad tev packet len: {total_len}'
            body = recv_exact(conn, total_len - 4)
            packets.append(body)
        conn.close()
        result['packets'] = packets
    except Exception as exc:
        result['error'] = exc
    finally:
        srv.close()


def check_tev_packets(packets, expect_w, expect_h):
    assert packets, 'no tev packets received'
    cr = packets[0]
    assert cr[0] == 4, f'expected CreateImage type 4, got {cr[0]}'
    off = 2  # type + grab_focus
    end = cr.index(0, off)
    off = end + 1
    w, h, nch = struct.unpack_from('<iii', cr, off)
    assert (w, h, nch) == (expect_w, expect_h, 3), (w, h, nch)
    off += 12
    chans = []
    for _ in range(nch):
        cend = cr.index(0, off)
        chans.append(cr[off:cend].decode('ascii'))
        off = cend + 1
    assert chans == ['R', 'G', 'B'], chans
    seen = set()
    for pkt in packets[1:]:
        assert pkt[0] == 3, f'expected UpdateImage type 3, got {pkt[0]}'
        pos = 2
        pos = pkt.index(0, pos) + 1  # title
        cend = pkt.index(0, pos)
        ch = pkt[pos:cend].decode('ascii')
        pos = cend + 1
        tx, ty, tw, th = struct.unpack_from('<iiii', pkt, pos)
        pos += 16
        assert tw == expect_w and th == expect_h and tx == 0 and ty == 0, (tx, ty, tw, th)
        vals = struct.unpack_from(f'<{tw * th}f', pkt, pos)
        assert all(v == v and abs(v) < 1e30 for v in vals), f'non-finite tev pixel in {ch}'
        seen.add(ch)
    assert seen == {'R', 'G', 'B'}, seen


def run_cli_checks(exe, port):
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        scene = root / 'base.pbrt'
        out = root / 'out.pfm'
        scene.write_text(BASE_SCENE.format(w=64, h=64, spp=4), encoding='ascii')

        def run(args, check=True):
            return subprocess.run([str(exe)] + args, capture_output=True, text=True, timeout=30, check=check)

        # --quick shrinks 64x64 -> 16x16 and succeeds
        out.unlink(missing_ok=True)
        run(['--quiet', '--quick', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (16, 16), f'--quick expected 16x16, got {w}x{h}'

        # --pixel 3,4 produces 1x1 output
        out.unlink(missing_ok=True)
        run(['--quiet', '--pixel', '3,4', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (1, 1), f'--pixel expected 1x1, got {w}x{h}'

        # CSV --pixelbounds and --cropwindow
        out.unlink(missing_ok=True)
        run(['--quiet', '--pixelbounds', '2,6,1,5', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (4, 4), f'--pixelbounds CSV expected 4x4, got {w}x{h}'

        out.unlink(missing_ok=True)
        run(['--quiet', '--cropwindow', '0.25,0.75,0.25,0.75', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (32, 32), f'--cropwindow CSV expected 32x32, got {w}x{h}'

        # Jitter / texture filtering / displacement edge scale flags
        small = root / 'small.pbrt'
        small.write_text(BASE_SCENE.format(w=16, h=12, spp=2), encoding='ascii')
        run(['--quiet', '--disable-pixel-jitter', '--disable-wavelength-jitter',
             '--disable-texture-filtering', '--displacement-edge-scale', '2.0',
             '--outfile', str(out), str(small)])
        assert read_pfm(out)[:2] == (16, 12)

        # --disable-image-textures collapses 4x4 checkerboard to uniform average color
        tex = root / 'checker.pfm'
        write_checker_pfm(tex, 4, 4)
        tex_scene = root / 'tex.pbrt'
        tex_scene.write_text(f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 16
LookAt 0 0 -2  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" 2
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "distant" "point3 from" [0 0 -1] "point3 to" [0 0 0] "rgb L" [1 1 1]
Texture "chk" "spectrum" "imagemap" "string filename" ["{tex.name}"]
Material "diffuse" "texture reflectance" "chk"
Shape "trianglemesh" "point3 P" [-5 -5 0  5 -5 0  5 5 0  -5 5 0] "point2 uv" [0 0  1 0  1 1  0 1] "integer indices" [0 1 2 0 2 3]
''', encoding='ascii')
        out_on = root / 'tex_on.pfm'
        out_off = root / 'tex_off.pfm'
        run(['--quiet', '--disable-texture-filtering', '--disable-pixel-jitter',
             '--disable-wavelength-jitter', '--outfile', str(out_on), str(tex_scene)])
        run(['--quiet', '--disable-image-textures', '--disable-pixel-jitter',
             '--disable-wavelength-jitter', '--outfile', str(out_off), str(tex_scene)])
        _, _, von = read_pfm(out_on)
        _, _, voff = read_pfm(out_off)
        span_on = max(von[0::3]) - min(von[0::3])
        span_off = max(voff[0::3]) - min(voff[0::3])
        assert span_on > 0.1, f'expected varied checker texture, span={span_on}'
        assert span_off < 1e-4, f'--disable-image-textures expected uniform color, span_off={span_off} (span_on={span_on})'

        # --force-diffuse changes mirror conductor appearance
        mir = root / 'mir.pbrt'
        mir.write_text(MIRROR_SCENE, encoding='ascii')
        out_m = root / 'mir.pfm'
        out_fd = root / 'mir_fd.pfm'
        run(['--quiet', '--outfile', str(out_m), str(mir)])
        run(['--quiet', '--force-diffuse', '--outfile', str(out_fd), str(mir)])
        _, _, vm = read_pfm(out_m)
        _, _, vfd = read_pfm(out_fd)
        assert vm != vfd, '--force-diffuse did not change mirror conductor render'

        # Unknown flag must fail
        p_unk = run(['--nonexistent-flag-xyz', str(small)], check=False)
        assert p_unk.returncode != 0, 'unknown flag should exit non-zero'

        # --display-server loopback tev test
        result = {'ready': threading.Event()}
        th = threading.Thread(target=run_tev_server, args=(16, 12, result), daemon=True)
        th.start()
        assert result['ready'].wait(5.0)
        run(['--quiet', '--display-server', f"127.0.0.1:{result['port']}",
             '--outfile', str(out), str(small)])
        th.join(10.0)
        assert 'error' not in result, f'tev server error: {result.get("error")}'
        check_tev_packets(result.get('packets', []), 16, 12)

        if port in ('c', 'zig', 'cpp', 'v4o'):
            # --render-coord-sys valid and invalid
            for rcs in ('camera', 'cameraworld', 'world'):
                run(['--quiet', '--render-coord-sys', rcs, '--outfile', str(out), str(small)])
            p_bad_rcs = run(['--quiet', '--render-coord-sys', 'bogus', '--outfile', str(out), str(small)], check=False)
            assert p_bad_rcs.returncode != 0, f'invalid --render-coord-sys rc={p_bad_rcs.returncode}'

        if port in ('c', 'zig'):
            # Unsupported compatibility flags emit explicit stderr warnings (0 silent no-ops)
            for args in (
                ['--log-level', 'verbose'],
                ['--log-file', str(root / 'x.log')],
                ['--mse-reference-image', 'ref.exr'],
                ['--mse-reference-out', 'mse.txt'],
                ['--debugstart', '0,0,0'],
                ['--pixelstats'],
                ['--log-utilization'],
                ['--write-partial-images'],
            ):
                p_w = run(['--quiet'] + args + ['--outfile', str(out), str(small)], check=True)
                assert 'warning: option' in p_w.stderr, f'missing warning for {args}: {p_w.stderr!r}'


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--port', choices=('c', 'll', 'zig', 'cpp', 'v4o'), required=True)
    ap.add_argument('renderer', type=Path)
    args = ap.parse_args()
    run_cli_checks(args.renderer.resolve(strict=True), args.port)
    print(f'PASS: CLI flags ({args.port}): {args.renderer}')


if __name__ == '__main__':
    main()
