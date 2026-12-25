"""Link a single synthetic IR function, never a renderer or a training run."""

from pathlib import Path
import platform
import re
import shutil
import subprocess as sp
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name('profile.py')


def llvm23():
    return (sys.platform == 'linux' and platform.machine() == 'x86_64' and
            all(shutil.which(tool) and re.search(r'\b23\.', sp.check_output(
                [tool, '--version'], text=True)) for tool in
                ('clang', 'ld.lld', 'opt', 'llvm-profdata', 'llvm-nm', 'llvm-readobj')))


class ProfileTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.build = Path(tmp.name)
        self.profile = self.build / 'counts.profdata'
        self.base = self.build / 'pbrt'
        self.base.write_bytes(b'normal binary')

    def invoke(self, port, *args):
        return sp.run([sys.executable, SCRIPT, port, '--build', self.build, *args],
                      text=True, capture_output=True)

    def test_invalid_combinations_fail_before_link(self):
        self.profile.touch()
        for args in ((), ('--generate', '--relocs'), ('--use', self.profile, '--relocs'),
                     ('--generate', '--use', self.profile)):
            with self.subTest(args=args):
                result = self.invoke('c', *args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(self.base.read_bytes(), b'normal binary')

    @unittest.skipUnless(llvm23(), 'requires LLVM 23 on Linux x86-64')
    def test_relocation_links(self):
        d = self.build
        obj = d / 'main.o'
        (d / 'obj').mkdir()
        (d / 'pbrt.objects').write_text(f'{obj}\n')
        header = b'lml-link-v2\n\0ld.lld\0native\0x86_64\0001\n4\n0\n0\n0\n0\nnative\0\0_start\0'
        (d / 'pbrt.link.stamp').write_bytes(
            bytes(16) + header + b'bcs:\n' + bytes(obj) + b'\0libs:\n' + bytes(16))
        for port, mode, cpu in [('c', 'full', None), ('c', 'thin', None),
                                ('v4z', 'full', None),
                                ('ll', 'full', 'native'), ('ll', 'full', 'x86-64-v3')]:
            with self.subTest(port=port, lto=mode, cpu=cpu):
                if cpu is not None:
                    header = f'lml-link-v2\n\0ld.lld\0native\0x86_64\0001\n4\n0\n0\n0\n0\n{cpu}\0\0_start\0'.encode()
                    (d / 'pbrt.link.stamp').write_bytes(
                        bytes(16) + header + b'bcs:\n' + bytes(obj) + b'\0libs:\n' + bytes(16))
                flag = f'-flto={mode}'
                (d / 'obj/.lto').write_text(flag)
                sp.run(['clang', '-O2', '-ffreestanding', flag, '-c', '-x', 'c', '-', '-o', obj],
                       input='volatile int data = 1; void _start(void) { ++data; }',
                       check=True, text=True)
                # Get the compiler's CFG hash, then supply a single synthetic count.
                ir = sp.check_output(['opt', '-disable-vp', '-passes=pgo-instr-gen', '-S', obj],
                                     text=True)
                cfg = re.search(r'@llvm.instrprof.increment\(ptr @__profn__start, i64 (\d+)', ir)
                self.assertIsNotNone(cfg)
                counts = d / 'counts.txt'
                counts.write_text(f':ir\n_start\n{cfg[1]}\n1\n7\n')
                sp.run(['llvm-profdata', 'merge', counts, '-o', self.profile], check=True)
                for args, name in [(['--relocs'], 'pbrt-relocs'),
                                   (['--use', self.profile], 'pbrt-pgo'),
                                   (['--use', self.profile, '--relocs'], 'pbrt-pgo-relocs')]:
                    result = self.invoke(port, *args)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), str(d / name))
                    self.assertNotIn('warning:', result.stderr)
                    sections = sp.check_output(['llvm-readobj', '--sections', d / name], text=True)
                    self.assertEqual('Name: .rela.text' in sections, '--relocs' in args)
                    self.assertEqual(self.base.read_bytes(), b'normal binary')


if __name__ == '__main__':
    unittest.main()
