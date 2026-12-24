#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Check per-launch feature paths using one fresh captured Xcode head.

This checks feature-edge precision independently of unresolved runtime fallbacks.
It does not assert an exact complete selection or authorize native execution.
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
    args = parser.parse_args()
    tool = args.tool.resolve(strict=True)
    work = (args.work or Path(tempfile.mkdtemp(prefix='launch-inputs-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    app, bundle = work / 'source', work / 'retained'
    graph = bundle / 'head-graph.json'
    print('Retained products and reports in', work, flush=True)

    def run(*command):
        return subprocess.check_output(command, cwd=app, text=True).strip()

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
        run(tool, 'select', '--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo',
            '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', args.destination,
            '--strict-mappings', '--base', (work / 'base').read_text(), '--head', 'HEAD', '--head-only',
            '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle,
            '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO',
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
    args.output.write_text(json.dumps(ledger, indent=2, sort_keys=True) + '\n')
    print('Launch paths validated; independent fallback selection remains visible.', flush=True)


if __name__ == '__main__':
    main()
