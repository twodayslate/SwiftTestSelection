#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Reject stale fixture evidence before executing an analyzer or Xcode."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class LaunchInputsControlTests(unittest.TestCase):
    def test_mismatched_capture_provenance_never_invokes_analyzer(self):
        helpers = [ROOT / 'Scripts/capture-build.py'] + [ROOT / 'Scripts/Experimental' / name for name in
                  ['prepare_sil_capture.py', 'capture_swiftc.py', 'capture_inputs.py', 'macro_launcher.py']]
        helper_identity = hashlib.sha256(json.dumps(
            {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in helpers},
            sort_keys=True, separators=(',', ':')).encode()).hexdigest()
        for field, message in [('analyzerExecutable', 'different analyzer executable'),
                               ('buildTimeSIL', 'different capture helper')]:
            with self.subTest(field=field), tempfile.TemporaryDirectory(prefix='launch-control-') as directory:
                work = Path(directory)
                (work / 'source').mkdir()
                retained = work / 'retained'
                retained.mkdir()
                # Even an invalid graph must not reach an analyzer after its
                # captured executable/helper identity fails authentication.
                (retained / 'head-graph.json').write_text('invalid archive')
                (work / 'capture.json').write_text('{}')
                marker = work / 'analyzer-invoked'
                tool = work / 'analyzer'
                tool.write_text('#!' + sys.executable + '\nfrom pathlib import Path\nPath(' +
                                repr(str(marker)) + ').touch()\nraise SystemExit(77)\n')
                tool.chmod(0o700)
                identity = dict(analyzerExecutable=hashlib.sha256(tool.read_bytes()).hexdigest(),
                                buildTimeSIL=helper_identity)
                identity[field] = '0' * 64
                (retained / 'complete.json').write_text(json.dumps(dict(inputIdentity=identity)))
                output = work / 'ledger.json'
                result = subprocess.run([sys.executable, '-B', str(ROOT / 'Scripts/xcode_launch_inputs_test.py'),
                                         '--tool', str(tool), '--destination', 'unused', '--work', str(work),
                                         '--output', str(output)], capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertFalse(marker.exists(), result.stdout + result.stderr)
                self.assertFalse(output.exists())


if __name__ == '__main__':
    unittest.main()
