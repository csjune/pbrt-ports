"""Check the FP64 fixture fallback on hosts without directory symlinks."""
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import gen_fp64


class FixtureTests(unittest.TestCase):
    def test_incremental_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / 'cs'
            dst = Path(tmp) / 'build-double/cs'
            data = Path('tests/Pbrt.Tests/Data')
            (src / data).mkdir(parents=True)
            dst.parent.mkdir()
            (src / 'unrelated.txt').write_bytes(b'ignore')
            (src / data / 'a.exr').write_bytes(b'old')
            with patch.object(Path, 'symlink_to', side_effect=OSError):
                gen_fp64._stage_test_images(dst, src)
                self.assertEqual((dst / data / 'a.exr').read_bytes(), b'old')
                (src / data / 'a.exr').write_bytes(b'new')
                (src / data / 'b.exr').write_bytes(b'added')
                gen_fp64._stage_test_images(dst, src)
            self.assertEqual((dst / data / 'a.exr').read_bytes(), b'new')
            self.assertEqual((dst / data / 'b.exr').read_bytes(), b'added')
            self.assertFalse((dst / 'unrelated.txt').exists())


if __name__ == '__main__':
    unittest.main()
