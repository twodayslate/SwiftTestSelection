#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Check per-launch feature paths using one fresh captured Xcode head.

This checks feature-edge precision independently of unresolved runtime fallbacks.
Optional execution verifies retained products and checks the exact native leaves;
neither mode asserts an exact complete dependency selection.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'Fixtures/LaunchEnvironment'
PREFIX = 'CheckoutUITests/Journeys/'


def prepare(app):
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', app)
    source = app / 'App/App.swift'
    source.write_text(source.read_text().replace('"Hello, checkout"', 'fixtureText()'))
    for name, path in [('Launch.swift', 'App/Common.swift'), ('Settings.swift', 'App/Sharing.swift'),
                       ('Journeys.swift', 'CheckoutUITests/CheckoutUITests.swift')]:
        shutil.copyfile(FIXTURE / name, app / path)
    (app / 'App/Notes.swift').write_text('func notesTitle() -> String { "Notes" }\n')
    (app / 'UnitTests/ProductionTests.swift').write_text('''import Testing
@Test func independent() { #expect(1 + 1 == 2) }
''')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--execute', action='store_true',
                        help='Verify retained products, run them without rebuilding and check every native leaf.')
    args = parser.parse_args()
    tool = args.tool.resolve(strict=True)
    work = (args.work or Path(tempfile.mkdtemp(prefix='launch-inputs-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    app, bundle = work / 'source', work / 'retained'
    graph = bundle / 'head-graph.json'
    print('Retained products and reports in', work, flush=True)

    def run(*command):
        return subprocess.check_output(command, cwd=app, text=True).strip()

    options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo',
               '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', args.destination,
               '--strict-mappings', '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    if not graph.exists():
        prepare(app)
        run('git', 'init', '-q')
        mapping = dict(version=3, runtimeDependencyPolicy='declared',
                       sourceLocationPolicy='diagnosticLineColumn', features=[
                           dict(name='launch', symbols=['**fixtureText**'], tests=[PREFIX.rstrip('/')]),
                           dict(name='settings', sources=['App/Sharing.swift'],
                                tests=[PREFIX + 'settings()', PREFIX + 'relaunch()'])],
                       launchEnvironmentRules=[dict(target='CheckoutUITests', applicationTarget='ImpactDemo',
                           source='App/Common.swift', sourceBlob=run('git', 'hash-object', 'App/Common.swift'),
                           declaration='Configuration.mode', key='MODE',
                           rationale='Every explicit launch override is compiler-bound; absence stays unknown.')])
        (app / '.swift-test-selection.json').write_text(json.dumps(mapping, indent=2) + '\n')
        changed = app / 'App/Sharing.swift'
        original = changed.read_text()
        changed.write_text(original.replace('"settings"', '"previous-settings"'))
        run('git', 'add', '.')
        run('git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'base')
        (work / 'base').write_text(run('git', 'rev-parse', 'HEAD'))
        changed.write_text(original)
        run('git', 'add', '.')
        run('git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'head')
        run(tool, 'select', *options, '--base', (work / 'base').read_text(), '--head', 'HEAD', '--head-only',
            '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle,
            '--format', 'json', '--output', work / 'capture.json')
    capture = json.loads((work / 'capture.json').read_text())
    decisions = capture.get('launchEnvironmentDecisions', [])
    assert len(decisions) == 1 and decisions[0]['status'] == 'validated', decisions
    decision = decisions[0]
    assert decision['valuesByTest'] == {PREFIX + 'settings()': ['settings'],
                                      PREFIX + 'notes()': ['notes'],
                                      PREFIX + 'relaunch()': ['notes', 'settings']}, decision
    assert list(decision['unprovenTests']) == [PREFIX + 'unknown()'], decision
    feature = sorted(e['test'] for e in capture['explanations']
                     if e['kind'] == 'explicitMapping' and e['path'][0] == 'launch')
    assert feature == [PREFIX + 'relaunch()', PREFIX + 'settings()', PREFIX + 'unknown()'], feature
    # Independent resource/startup/registration/callback uncertainty cannot be
    # cleared by a launch value. Retain whatever other selectors still require.
    fallback = sorted({t for d in capture['diagnostics'] for t in d['tests']})
    assert PREFIX + 'notes()' in fallback and PREFIX + 'notes()' in capture['selectedTests']
    builds = [e for e in capture['analysisEvents'] if e['phase'] == 'build']
    assert len(builds) == 1 and builds[0]['revision'] == run('git', 'rev-parse', 'HEAD')
    assert not any(e['phase'] == 'compilerReplay' for e in capture['analysisEvents'])
    ledger = dict(head=run('git', 'rev-parse', 'HEAD'), base=(work / 'base').read_text(),
                  artifact=capture['buildArtifactID'], headBuilds=1, baseBuilds=0, compilerReplays=0,
                  launchDecision=decision, featureCandidates=feature, independentFallbacks=fallback,
                  selected=capture['selectedTests'], exactSelectionProven=False)
    if args.execute:
        verified = json.loads(run(tool, 'verify-build', *options,
                                  '--report', work / 'capture.json', '--head-graph', graph))
        (work / 'verified.json').write_text(json.dumps(verified, indent=2) + '\n')
        expected = sorted(capture['selectedTests'])
        assert verified['shouldRun'] and sorted(verified['selectedTests']) == expected, verified
        assert verified['buildArtifactID'] == capture['buildArtifactID'], verified
        assert verified['headRevision'] == ledger['head'], verified
        assert sorted(verified['onlyTestingArguments']) == ['-only-testing:' + t for t in expected], verified
        result = work / 'verified-native.xcresult'
        with (work / 'verified-native.log').open('w') as log:
            subprocess.run(['xcodebuild', 'test-without-building', '-xctestrun', verified['xctestrun'],
                            '-destination', args.destination, '-parallel-testing-worker-count', '2',
                            '-resultBundlePath', str(result), *verified['onlyTestingArguments']],
                           cwd=app, stdout=log, stderr=subprocess.STDOUT, check=True)
        native = json.loads(run('xcrun', 'xcresulttool', 'get', 'test-results', 'tests',
                                '--path', result, '--compact'))
        (work / 'verified-native-tests.json').write_text(json.dumps(native, indent=2) + '\n')
        leaves = []

        def visit(node):
            if isinstance(node, dict):
                if node.get('nodeType') == 'Test Case':
                    prefix = 'test://com.apple.xcode/ImpactDemo/'
                    identity = node.get('nodeIdentifierURL', '')
                    assert identity.startswith(prefix), node
                    assert node.get('result') == 'Passed', node
                    leaves.append(identity[len(prefix):])
                for value in node.values():
                    visit(value)
            elif isinstance(node, list):
                for value in node:
                    visit(value)

        visit(native['testNodes'])
        assert sorted(leaves) == expected, dict(expected=expected, executed=leaves)
        # Check products again after execution as well as immediately before it.
        after = json.loads(run(tool, 'verify-build', *options,
                               '--report', work / 'capture.json', '--head-graph', graph))
        assert after == verified, after
        ledger['nativeExecution'] = dict(result=str(result), executed=sorted(leaves),
                                         verifiedBeforeAndAfter=True)
    args.output.write_text(json.dumps(ledger, indent=2, sort_keys=True) + '\n')
    print('Launch paths validated; independent fallback selection remains visible.', flush=True)
    if args.execute:
        print('Verified retained execution passed every selected native test.', flush=True)


if __name__ == '__main__':
    main()
