#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Exercise retained-bundle validation in CLI selection without Xcode or products."""
import argparse
import hashlib
import json
import os
import pathlib
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--tool', type=pathlib.Path, required=True)
tool = parser.parse_args().tool.resolve(strict=True)

with tempfile.TemporaryDirectory(prefix='impact-saved-graph-cli-') as temporary:
    root = pathlib.Path(temporary).resolve()
    project = root / 'App.xcodeproj'
    project.mkdir()
    (project / 'project.pbxproj').write_text('CLI fixture; never built')
    for args in [['init', '-q'], ['add', '.'], ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'Fixture']]:
        subprocess.run(['git', *args], cwd=root, check=True, capture_output=True)
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
    calls = root / 'unexpected-xcode-calls'
    bin_dir = root / 'bin'
    bin_dir.mkdir()
    for name in ['xcodebuild', 'xcrun']:
        mock = bin_dir / name
        mock.write_text('#!/usr/bin/env python3\nimport pathlib,sys\n'
                        f'pathlib.Path({str(calls)!r}).write_text("called")\n'
                        'sys.exit("Unexpected build or test command")\n')
        mock.chmod(0o755)
    env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ['PATH'])
    test = 'UnitTests/Suite/testOne()'
    graph = dict(schemaVersion=2, analysisKind='xcode-sil-and-ui-mappings', targets=[], tests=[test], diagnostics=[],
                 sources={}, modules={}, dependencies=dict(schemaVersion=1, toolchain='', functions={}, tests={}, diagnostics=[], testDiagnostics={}),
                 buildArtifact=dict(schemaVersion=1, id='fixture', revision=revision,
                                    context=dict(container='project', path='App.xcodeproj', scheme='App', destination='platform=macOS',
                                                 configuration='', testPlan='', mappings='.swift-test-selection.json', sdkAndArchitecture='Debug|macosx|macosx|arm64'),
                                    toolchain='fixture', buildLogDigest='log', buildSettingsDigest='settings',
                                    productsDirectory=str(root / 'absent-products'), xctestrun='Tests.xctestrun', products={'Tests.xctestrun': 'digest'}))
    data = json.dumps(graph).encode()
    manual = root / 'manual.json'
    manual.write_bytes(data)
    bundle = root / 'retained'
    bundle.mkdir()
    retained = bundle / 'head-graph.json'
    retained.write_bytes(data)
    complete = dict(schemaVersion=1, graphDigest=hashlib.sha256(data).hexdigest(), inputIdentity={})
    completion = bundle / 'complete.json'
    completion.write_text(json.dumps(complete))
    common = [str(tool), 'select', '--project', str(project), '--scheme', 'App', '--destination', 'platform=macOS',
              '--base', revision, '--head', revision, '--format', 'json']

    def export(path, *options):
        return subprocess.run([str(tool), 'graph', '--head-graph', str(path), *map(str, options)],
                              cwd=root, env=env, text=True, capture_output=True)

    binary = root / 'manual.bin'
    result = export(manual, '--format', 'binary', '--output', binary)
    assert result.returncode == 0, result.stderr
    assert binary.read_bytes().startswith(b'STIGRAPH1\n')
    assert json.loads(export(binary).stdout) == json.loads(export(manual).stdout)
    # Redirect binary stdout as callers do in a shell; any appended text makes
    # the resulting archive fail its internal checksum when loaded again.
    redirected = root / 'redirected.bin'
    for graph_path in [manual, binary]:
        with redirected.open('wb') as output:
            result = subprocess.run([str(tool), 'graph', '--head-graph', str(graph_path), '--format', 'binary'],
                                    cwd=root, env=env, stdout=output, stderr=subprocess.PIPE)
        assert result.returncode == 0, result.stderr
        result = export(redirected)
        assert result.returncode == 0, result.stderr
        assert json.loads(result.stdout) == json.loads(export(manual).stdout)
    assert export(binary, '--format', 'dot').stdout.startswith('digraph')
    alias = root / 'alias'
    alias.symlink_to(binary)
    hardlink = root / 'hardlink'
    os.link(binary, hardlink)
    for path in [binary, alias, hardlink]:
        result = export(binary, '--output', path)
        assert result.returncode != 0 and 'must not overwrite' in result.stderr
    for options in [('--format', 'unknown'), ('--base', revision), ('--head-graph', manual)]:
        assert export(binary, *options).returncode != 0
    print('PASS saved graph export round-trips JSON/compact without Xcode; invalid options and overwrite rejected')

    # Exercise both representations through exactly the same retained APIs.
    for representation in [data, binary.read_bytes()]:
        retained.write_bytes(representation)
        complete['graphDigest'] = hashlib.sha256(representation).hexdigest()
        completion.write_text(json.dumps(complete))
        for graph_path in [manual, retained]:
            result = subprocess.run([*common, '--base-graph', str(graph_path), '--head-graph', str(graph_path), '--full-suite'],
                                    cwd=root, env=env, text=True, capture_output=True)
            assert result.returncode == 0, result.stderr
            assert json.loads(result.stdout)['selectedTests'] == [test]
        assert json.loads(export(retained).stdout) == json.loads(export(manual).stdout)
        for marker in [completion, bundle / 'state']:
            assert export(retained, '--output', marker).returncode != 0
        print('PASS completed bundle remains selectable/exportable:', 'compact' if representation != data else 'JSON')

        for problem in ['incomplete', 'checksum', 'truncated', 'missingCompletion', 'schema', 'payload']:
            retained.write_bytes(representation)
            completion.write_text(json.dumps(complete))
            if problem == 'incomplete':
                (bundle / 'state').write_text('incomplete')
                expected = 'Retained build is incomplete'
            else:
                (bundle / 'state').unlink(missing_ok=True)
                expected = 'Retained head graph is incomplete, corrupt, or incompatible'
                if problem == 'checksum':
                    retained.write_bytes(representation + b'\n')
                elif problem == 'truncated':
                    retained.write_bytes(representation[:20])
                elif problem == 'missingCompletion':
                    completion.unlink()
                    # Interrupted publication retains its ownership marker. With
                    # neither marker, a standalone file is a manual capture.
                    (bundle / 'state').write_text('incomplete')
                    expected = 'Retained build is incomplete'
                elif problem == 'schema':
                    completion.write_text(json.dumps(dict(complete, schemaVersion=999)))
                else:
                    damaged = representation[:-1] + bytes([representation[-1] ^ 1])
                    retained.write_bytes(damaged)
                    completion.write_text(json.dumps(dict(complete, graphDigest=hashlib.sha256(damaged).hexdigest())))
                    expected = 'error:'
            output = root / 'rejected-export.json'
            result = export(retained, '--output', output)
            assert result.returncode != 0 and expected in result.stderr, (problem, result.stderr)
            assert not output.exists()
            for side in ['base', 'head']:
                for run in [False, True]:
                    base_graph, head_graph = (retained, manual) if side == 'base' else (manual, retained)
                    result = subprocess.run([*common, '--base-graph', str(base_graph), '--head-graph', str(head_graph), '--full-suite',
                                             *(['--run'] if run else [])], cwd=root, env=env, text=True, capture_output=True)
                    assert result.returncode != 0 and expected in result.stderr, (problem, side, run, result.stderr)
                    assert not result.stdout, 'Rejected bundles must not emit a selection report'
                    assert not calls.exists(), 'Rejected bundles must not invoke Xcode'
            print(f'PASS {problem} base/head rejected before export, selection or execution')
    assert not calls.exists()
