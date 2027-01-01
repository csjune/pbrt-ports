"""Check port selection with local push and pull request payloads."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest


FILTER = Path(__file__).resolve().parents[1] / '.github/workflows/changed-ports.yml'
PORTS = {'c', 'cs', 'll', 'v4o', 'cpp', 'zig'}


@unittest.skipUnless(os.name == 'posix' and shutil.which('bash') and shutil.which('jq'),
                     'The workflow uses Bash and jq')
class ChangedPorts(unittest.TestCase):
    def selected(self, event, caller, files):
        context = {
            'github.event_name': event, 'github.repository': 'local/fixture',
            'github.event.pull_request.number': '1', 'github.event.before': '1' * 40,
            'github.sha': '2' * 40,
        }
        # Run the actual filter, with gh reading local JSON instead of the network.
        step = FILTER.read_text(encoding='utf-8').split('run: |\n', 1)[1]
        script = re.sub(r'\$\{\{\s*([\w.]+)\s*}}', lambda m: context[m[1]], textwrap.dedent(step))
        stub = """gh() {
            if [[ "${4:-}" == --jq ]]; then jq -r "$5"; else cat; fi
        }
        """
        payload = files if event == 'pull_request' else {'files': files}
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / 'output'
            env = dict(PATH=os.environ['PATH'], GITHUB_OUTPUT=str(output), WORKFLOW_FILE=caller)
            subprocess.run(['bash', '--noprofile', '--norc', '-c', stub + script],
                           cwd=tmp, env=env, text=True, input=json.dumps(payload), check=True,
                           stdout=subprocess.DEVNULL, timeout=10)
            flags = dict(line.split('=', 1) for line in output.read_text().splitlines())
        self.assertEqual(flags.keys(), PORTS)
        self.assertLessEqual(set(flags.values()), {'true', 'false'})
        return {port for port in PORTS if flags[port] == 'true'}

    @staticmethod
    def cpu_math_ports(caller):
        ports = {'c', 'cpp', 'v4o', 'cs'}
        if caller == 'ci.yml':
            ports.add('ll')
        return ports

    def test_moves(self):
        for event in ('push', 'pull_request'):
            for caller in ('ci.yml', 'macos.yml'):
                v4o = {'v4o', 'cpp'} if caller == 'ci.yml' else {'v4o'}
                fixtures = PORTS if caller == 'ci.yml' else v4o
                cpp_checks = {'c', 'cs', 'll', 'zig'} if caller == 'ci.yml' else set()
                for old, new, expected in (
                    ('cpp/tools/run_tests.py', 'docs/run_tests.py', {'cpp'}),
                    ('cpp/tools/check_test_inventory.py', 'docs/moved.py', {'cpp', 'v4o'}),
                    ('docs/example.cpp', 'cpp/tests/example.cpp', {'cpp'}),
                    ('cpp/src/example.h', 'zig/example.h', {'cpp', 'zig'}),
                    ('v4o/src/pbrt/cameras.cpp', 'docs/cameras.cpp', v4o),
                    ('tools/check_camera_cli.py', 'docs/check_camera_cli.py', fixtures),
                    ('tools/render_cases.py', 'docs/render_cases.py', fixtures),
                    ('scenes/observatory/atlas.png', 'docs/observatory/atlas.png', fixtures),
                    ('tools/pgo/surface.pbrt', 'docs/scene.pbrt', PORTS),
                    ('.github/actions/compare-cpp/action.yml', 'docs/action.yml', cpp_checks),
                    ('data/math/cpu/base.h', 'docs/base.h', self.cpu_math_ports(caller)),
                    ('tools/check_function.py', 'docs/check.py',
                     {'c', 'll', 'zig'} if caller == 'ci.yml' else set()),
                    ('tools/cpu_math/gen_trig.py', 'docs/gen.py', {'cpp', 'v4o'}),
                    ('docs/sample.py', 'tools/check_cpu_math.py', {'cpp', 'v4o'}),
                    ('data/math/log64.h', 'docs/old.h', {'c'}),
                    ('tools/gen_sampling_f64.py', 'docs/old.py', {'c', 'zig'}),
                    ('docs/example.md', 'docs/moved.md', set()),
                ):
                    with self.subTest(event=event, caller=caller, old=old, new=new):
                        moved = dict(status='renamed', filename=new, previous_filename=old)
                        self.assertEqual(self.selected(event, caller, [moved]), expected)

    def test_shared_image_fixtures(self):
        cases = {
            'll/tests/data/triangle-filter.ptx': PORTS,
            'll/tests/data/quad-filter.ptx': PORTS,
            'll/tests/data/rgb-filter.ptx': {'ll', 'cs', 'v4o', 'cpp'},
            'll/tests/data/quad-tiled.ptx': {'ll', 'c', 'zig', 'cs', 'v4o'},
            'll/tests/data/comp_piz.exr': {'ll', 'c', 'zig', 'cs', 'cpp'},
            'll/tests/data/comp_dwaa_v1.exr': {'ll', 'c', 'zig', 'cs', 'cpp'},
            'll/tests/data/comp_dwaa_v2.exr': {'ll', 'c', 'zig', 'cs', 'cpp'},
            'll/tests/data/invalid.exr': {'ll', 'c', 'zig'},
            'll/tests/data/measured.bsdf': {'ll', 'c', 'zig', 'cs'},
            'cs/tests/Pbrt.Tests/Data/piz16.exr': PORTS,
            'cs/tests/Pbrt.Tests/Data/dwaa-idct.exr': {'cs', 'll', 'c', 'zig'},
            'cs/tests/Pbrt.Tests/Data/b44-plinear.exr': {'cs', 'c', 'zig', 'cpp', 'v4o'},
            'cs/tests/Pbrt.Tests/Data/dwaa-rgba.exr': {'cs', 'll', 'cpp', 'v4o'},
            'cs/tests/Pbrt.Tests/Data/dwaa-tiled-layers.exr': {'cs', 'll', 'cpp', 'v4o'},
            'cs/tests/Pbrt.Tests/Data/dwab-y.exr': PORTS,
            'cs/tests/Pbrt.Tests/Data/multipart.exr': {'cs', 'll', 'cpp', 'v4o'},
            'cs/tests/Pbrt.Tests/Data/unrelated.exr': {'cs'},
        }
        for caller in ('ci.yml', 'macos.yml'):
            for filename, expected in cases.items():
                with self.subTest(caller=caller, filename=filename):
                    files = [dict(status='modified', filename=filename)]
                    self.assertEqual(self.selected('push', caller, files), expected)

    def test_ordinary_paths(self):
        for event in ('push', 'pull_request'):
            for caller in ('ci.yml', 'macos.yml'):
                for file, expected in (('data/math/cpu/trig_tables.inc', self.cpu_math_ports(caller)),
                                       ('tools/check_function.py', {'c', 'll', 'zig'} if caller == 'ci.yml' else set()),
                                       ('tools/check_render_parity.py', PORTS if caller == 'ci.yml' else {'v4o'}),
                                       ('tools/test_cpu_math.py', {'cpp', 'v4o'}),
                                       ('cs/tools/gen-cpu-math.py', {'cs'})):
                    self.assertEqual(self.selected(event, caller, [dict(status='added', filename=file)]), expected)
            cases = [dict(status='modified', filename='cpp/Makefile'),
                     dict(status='added', filename='docs/notes.md')]
            self.assertEqual(self.selected(event, 'ci.yml', cases), {'cpp'})
            workflow = [dict(status='modified', filename='.github/workflows/macos.yml')]
            self.assertEqual(self.selected(event, 'macos.yml', workflow), PORTS)
            self.assertEqual(self.selected(event, 'ci.yml', workflow), set())
