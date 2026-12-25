"""Test the build-time training protocol with fake renderers and a fake merger."""

from pathlib import Path
import subprocess as sp
import tempfile
import unittest

if __package__:
    from . import train_pgo
else:
    import train_pgo


class TrainingTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix='pgo test ')))
        self.profile = self.root / 'cache/train.profdata'
        self.header = self.profile.with_name('profile.h')
        self.scenes = [self.root / 'one.pbrt', self.root / 'two $x.pbrt']
        for scene in self.scenes:
            scene.write_text(scene.name)
        self.merger = self.script('llvm-profdata', '''
import sys
from pathlib import Path
assert sys.argv[1] == 'merge' and sys.argv[-2] == '-o'
Path(sys.argv[-1]).write_bytes(b''.join(Path(p).read_bytes() for p in sys.argv[2:-2]))
''')

    def script(self, name, text):
        path = self.root / name
        path.write_text('#!/usr/bin/env python3\n' + text)
        path.chmod(0o700)
        return path

    def test_isolated_counts_and_same_path_profile_refresh(self):
        for port in ('c', 'll', 'cpp', 'v4o'):
            with self.subTest(port=port):
                writer = ('Path(os.environ["LLVM_PROFILE_FILE"]).write_bytes(data)'
                          if port == 'v4o' else 'os.write(9, data)')
                renderer = self.script('trainer', '''
import sys, os
from pathlib import Path
Path(sys.argv[sys.argv.index('--outfile') + 1]).write_bytes(b'PF')
data = Path(sys.argv[-1]).read_bytes()
''' + writer)
                train_pgo.train(port, renderer, self.scenes, self.profile, self.merger, self.header)
                self.assertEqual(self.profile.read_bytes(), b'one.pbrttwo $x.pbrt')
                old = self.header.read_bytes()
                train_pgo.train(port, renderer, self.scenes[:1], self.profile, self.merger, self.header)
                self.assertEqual(self.profile.read_bytes(), b'one.pbrt')
                self.assertNotEqual(self.header.read_bytes(), old)
                self.assertEqual(set(self.profile.parent.iterdir()), {self.profile, self.header})

    def test_failure_does_not_publish_bad_counts(self):
        self.profile.parent.mkdir()
        self.profile.write_bytes(b'prior')
        for body, error in [('raise SystemExit(2)', sp.CalledProcessError), ('', RuntimeError)]:
            renderer = self.script('trainer', body)
            with self.assertRaises(error):
                train_pgo.train('ll', renderer, self.scenes, self.profile, self.merger)
            self.assertEqual(self.profile.read_bytes(), b'prior')
            self.assertEqual(list(self.profile.parent.iterdir()), [self.profile])
