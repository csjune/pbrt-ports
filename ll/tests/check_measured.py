"""Exercise the actual internal RGL kernels without exporting test entry points."""
import argparse
import re
from pathlib import Path
import subprocess
import tempfile

# CPU PiecewiseLinear2D<2> (normalized) and <0> (raw); input bytes stay
# binary32 even with PBRT_FLOAT_AS_DOUBLE. Both axes use nontrivial patches.
EXPECTED = {
    'float': (0x3EC8C34F, 0x3F1BAC94, 0x3F955DB0, 0x3F908FCC, 0x3F69EB86),
    'double': (0x3FD91869E5D798B4, 0x3FE37592658B3464, 0x3FF2ABB606797C48,
               0x3FF211F980000000, 0x3FED3D70A0000000),
}

PROBE = '''
define i32 @probe_tensor(ptr %data, i64 %size) {
entry:
  %rgl = call ptr @rgl_parse_tensor(ptr %data, i64 %size)
  %valid = icmp ne ptr %rgl, null
  %result = zext i1 %valid to i32
  call void @rgl_free(ptr %rgl)
  ret i32 %result
}

define i32 @probe(ptr %data, ptr %out) {
entry:
  %p = alloca %struct.PL2D, align 16
  %q = alloca %struct.PL2D, align 16
  %a = call i32 @pl2d_init_cdf(ptr %p, ptr %data, i32 4, i32 3, i32 1, i32 2, ptr null, ptr null)
  %b = call i32 @pl2d_init_raw(ptr %q, ptr %data, i32 4, i32 3, i32 1, i32 1, i32 1, ptr null, ptr null, ptr null)
  %ok = and i32 %a, %b
  %s = call %struct.PLSample @pl2d_sample2_pw(ARGS)
  %x = extractvalue %struct.PLSample %s, 0, 0
  %y = extractvalue %struct.PLSample %s, 0, 1
  %pdf = extractvalue %struct.PLSample %s, 1
  %eval = call T @pl2d_eval2_pw(ARGS)
  %raw = call T @pl2d_eval0(ptr %q, POS)
STORES
  call void @pl2d_free_fields(ptr %p)
  call void @pl2d_free_fields(ptr %q)
  ret i32 %ok
}
'''

DRIVER = r'''
#include <stdint.h>
#include <math.h>
float lml_next_float_up(float x) { return nextafterf(x, INFINITY); }
float lml_next_float_down(float x) { return nextafterf(x, -INFINITY); }
double lml_next_double_up(double x) { return nextafter(x, INFINITY); }
double lml_next_double_down(double x) { return nextafter(x, -INFINITY); }
float lml_safe_sqrtf(float x) { return sqrtf(fmaxf(0,x)); }
double lml_safe_sqrt_f64(double x) { return sqrt(fmax(0,x)); }
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static int calls, fail_at, live;
void *lml_alloc_zero(uint64_t n) {
    if (++calls == fail_at) return NULL;
    void *p = calloc(1, n);
    if (p) ++live;
    return p;
}
void lml_free(void *p) {
    if (p) --live;
    free(p);
}
extern int probe_tensor(const void *, uint64_t);
extern int probe(float *, T *);
static const unsigned char tensor[] = {TENSOR_BYTES};
int main(void) {
    // Count allocations on the success path, then fail each allocation in
    // isolation. Every partially initialized table must release its fields.
    if (probe_tensor(tensor, sizeof(tensor) / 2) || live) return 2;
    calls = 0;
    if (!probe_tensor(tensor, sizeof(tensor)) || live || !calls) return 3;
    int total = calls;
    for (int i = 1; i <= total; ++i) {
        calls = 0;
        fail_at = i;
        if (probe_tensor(tensor, sizeof(tensor)) || calls < i || live) {
            fprintf(stderr, "failed allocation %d of %d, %d outstanding\n", i, total, live);
            return 4;
        }
        fail_at = 0;
        if (!probe_tensor(tensor, sizeof(tensor)) || live) return 5;
    }
    float data[24]; T out[5];
    for (int i=0; i<24; ++i) data[i]=(i%7+1)*.17f;
    if (!probe(data,out) || live) return 1;
    for (int i=0; i<5; ++i) {
        uint64_t u = 0;
        memcpy(&u, &out[i], sizeof(T));
        printf("%llx\n", (unsigned long long)u);
    }
}
'''


def check(project, scalar):
    args = ('ptr %p, POS, %struct.ParamWeight {i32 0, T 1.0, T 0.0}, '
            '%struct.ParamWeight {i32 0, T 0.625, T 0.375}')
    stores = '\n'.join(f'  %ptr{i} = getelementptr T, ptr %out, i64 {i}\n'
                       f'  store T %{name}, ptr %ptr{i}'
                       for i, name in enumerate(('x', 'y', 'pdf', 'eval', 'raw')))
    wrapper = PROBE.replace('ARGS', args).replace('POS', '%struct.Vec2f {T 0.375, T 0.625}')
    wrapper = re.sub(r'\bT\b', scalar, wrapper.replace('STORES', stores))
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        ir = (project / 'lib/core/bssrdf.ll').read_text()
        (path / 'probe.ll').write_text(ir + wrapper)
        tensor = (Path(__file__).parent / 'data/measured.bsdf').read_bytes()
        driver = DRIVER.replace('TENSOR_BYTES', ','.join(map(str, tensor)))
        (path / 'test.c').write_text(re.sub(r'\bT\b', scalar, driver))
        subprocess.run(['llvm-extract', '--recursive', '--func=probe', '--func=probe_tensor',
                        '--rglob=^s_mf_', 'probe.ll', '-o', 'probe.bc'], cwd=path, check=True)
        subprocess.run(['clang', '-Wno-override-module', '-O2', 'probe.bc', 'test.c', '-lm', '-o', 'check'], cwd=path, check=True)
        results = subprocess.check_output([path / 'check']).splitlines()
        actual = tuple(int(x, 16) for x in results)
        if actual != EXPECTED[scalar]:
            raise AssertionError(f'{scalar} measured values: {list(map(hex,actual))}')
        print(scalar, 'measured table: OK')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('fp64', type=Path)
    check(Path(__file__).resolve().parents[1], 'float')
    check(parser.parse_args().fp64, 'double')
