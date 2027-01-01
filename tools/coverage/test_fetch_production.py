"""Exercise the production scene cache without a renderer or network access."""

from hashlib import sha256
import io
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import fetch_production as fetcher
import production


class FetchTest(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.scenes = Path(folder.name) / 'scenes'
        self.cases = ['production/ganesha/*']
        self.root = 'ganesha/ganesha.pbrt'
        self.include = 'ganesha/geometry.pbrt'
        self.mesh = 'landscape/mesh 1.ply'
        self.files = {
            self.root: b'WorldBegin\nInclude "geometry.pbrt"\n',
            self.include: b'Shape "plymesh" "string filename" ["../landscape/mesh 1.ply"]\n',
            self.mesh: b'fixture',
        }
        signature = sha256()
        for ref, path in [('../landscape/mesh 1.ply', self.mesh), ('geometry.pbrt', self.include)]:
            signature.update(ref.encode() + b'\0' + sha256(self.files[path]).digest())
        self.pin(self.files[self.root], signature.hexdigest())
        self.requests = []

        def read(url, timeout):
            prefix = f'https://raw.githubusercontent.com/mmp/pbrt-v4-scenes/{production.REVISION}/'
            self.assertTrue(url.startswith(prefix))
            self.assertNotIn(' ', url)
            name = url.removeprefix(prefix).replace('%20', ' ')
            self.requests.append(name)
            return io.BytesIO(self.files[name])

        mock = patch.object(fetcher, 'urlopen', side_effect=read)
        mock.start()
        self.addCleanup(mock.stop)

    def pin(self, root, signature=''):
        info = self.root, sha256(root).hexdigest(), signature
        mock = patch.dict(production.SOURCES, ganesha=info)
        mock.start()
        self.addCleanup(mock.stop)

    def test_subset_and_cache_hits(self):
        existing = self.scenes / self.include
        existing.parent.mkdir(parents=True)
        existing.write_bytes(self.files[self.include])
        original = existing.stat()
        self.assertEqual(fetcher.fetch(self.scenes, self.cases), (3, 2))
        self.assertEqual(self.requests, [self.root, self.mesh])
        self.assertEqual(fetcher.fetch(self.scenes, self.cases), (3, 0))
        self.assertEqual(len(self.requests), 2)
        self.assertEqual(existing.stat().st_ino, original.st_ino)
        files = {p.relative_to(self.scenes).as_posix(): p.read_bytes()
                 for p in self.scenes.rglob('*') if p.is_file()}
        self.assertEqual(files, self.files)

    def test_offline_checks_sibling_assets_before_rendering(self):
        for relative in (self.root, self.include):
            path = self.scenes / relative
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_bytes(self.files[relative])
        with self.assertRaisesRegex(ValueError, 'landscape/mesh 1.ply'):
            fetcher.fetch(self.scenes, [], inputs=['ganesha'], offline=True)
        self.assertFalse(self.requests)
        self.assertFalse((self.scenes / self.mesh).exists())
        self.assertEqual(fetcher.fetch(self.scenes, [], inputs=['ganesha']), (3, 1))
        self.assertEqual(self.requests, [self.mesh])
        self.assertEqual(fetcher.fetch(self.scenes, self.cases, offline=True), (3, 0))
        (self.scenes / self.mesh).write_bytes(b'another file')
        with self.assertRaisesRegex(ValueError, 'asset SHA-256'):
            fetcher.fetch(self.scenes, [], inputs=['ganesha'], offline=True)
        self.assertEqual(self.requests, [self.mesh])

    def test_night_assets_can_be_checked_separately_from_variants(self):
        self.assertNotIn('pavilion-night', {c.scene for c in production.CASES})
        self.assertIn('pavilion-night', production.SOURCES)
        sibling = 'ganesha/night.pbrt'
        self.files[sibling] = self.files[self.root]
        signature = production.SOURCES['ganesha'][1:]
        with patch.dict(production.SOURCES, {'pavilion-night': (sibling, *signature)}):
            inputs = ['pavilion-night', 'ganesha']
            self.assertEqual(fetcher.fetch(self.scenes, [], inputs=inputs), (4, 4))
            self.assertCountEqual(self.requests, self.files)
            self.assertEqual(fetcher.fetch(self.scenes, [], inputs=inputs, offline=True), (4, 0))

    def test_corrupt_download_not_published(self):
        for name, error in [(self.root, 'root scene SHA-256'), (self.mesh, 'asset SHA-256')]:
            with self.subTest(name=name), patch.dict(self.files, {name: b'bad payload'}):
                self.requests.clear()
                with self.assertRaisesRegex(ValueError, error):
                    fetcher.fetch(self.scenes, self.cases)
                self.assertFalse(list(self.scenes.iterdir()))
                if name == self.root:
                    self.assertEqual(self.requests, [self.root])

    def test_invalid_cache_not_overwritten(self):
        fetcher.fetch(self.scenes, self.cases)
        cached = self.scenes / self.mesh
        cached.write_bytes(b'local edits')
        self.requests.clear()
        with self.assertRaisesRegex(ValueError, 'asset SHA-256'):
            fetcher.fetch(self.scenes, self.cases)
        self.assertEqual(cached.read_bytes(), b'local edits')
        self.assertFalse(self.requests)

    def test_retry_resets_partial_download(self):
        class Interrupted(io.BytesIO):
            def read(self, size):
                if self.tell():
                    raise ConnectionResetError()
                return super().read(size)

        responses = [Interrupted(b'partial response'), *(io.BytesIO(data) for data in self.files.values())]
        with patch.object(fetcher, 'urlopen', side_effect=responses), patch.object(fetcher, 'sleep'):
            self.assertEqual(fetcher.fetch(self.scenes, self.cases), (3, 3))

    def test_network_failure_leaves_no_partial_files(self):
        with patch.object(fetcher, 'urlopen', side_effect=TimeoutError), patch.object(fetcher, 'sleep'):
            with self.assertRaises(TimeoutError):
                fetcher.fetch(self.scenes, self.cases)
        self.assertFalse(list(self.scenes.iterdir()))

    def test_escape_rejected_before_download(self):
        for ref in ('../../outside.pbrt', '/outside.pbrt'):
            with self.subTest(ref=ref):
                self.files[self.root] = f'WorldBegin\nInclude "{ref}"\n'.encode()
                self.pin(self.files[self.root])
                self.requests.clear()
                with self.assertRaisesRegex(ValueError, 'invalid scene dependency'):
                    fetcher.fetch(self.scenes, self.cases)
                self.assertEqual(self.requests, [self.root])
                self.assertFalse(list(self.scenes.iterdir()))

    def test_symlink_cannot_redirect_download(self):
        self.scenes.mkdir()
        link = self.scenes / 'landscape'
        link.symlink_to(self.scenes.parent, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, 'symlink'):
            fetcher.fetch(self.scenes, self.cases)
        self.assertNotIn(self.mesh, self.requests)
        self.assertEqual(list(self.scenes.iterdir()), [link])
        self.assertFalse((self.scenes.parent / 'mesh 1.ply').exists())


if __name__ == '__main__':
    unittest.main()
