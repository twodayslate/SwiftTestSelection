#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Issues #133 and #135: compare dependency paths and UI mappings in fresh captures."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SIMPLE = '''protocol Feature { var value: Int { get }; func reduce() -> Int }
extension Feature { func reduce() -> Int { value } }
func send<R: Feature>(_ feature: R) -> Int { feature.reduce() }
func unknown(_ feature: any Feature) -> Int { send(feature) }
'''
ARGUMENT = '''protocol Feature { var value: Int { get }; func reduce(_ arg: Int) -> Int }
extension Feature { func reduce(_ arg: Int) -> Int { value + arg } }
func send<R: Feature>(_ feature: R) -> Int { feature.reduce(0) }
'''
INOUT = '''protocol Feature { var value: Int { get }; func reduce(_ state: inout Int) -> Int }
extension Feature { func reduce(_ state: inout Int) -> Int { state += 1; return value } }
func send<R: Feature>(_ feature: R) -> Int { var state = 0; return feature.reduce(&state) }
'''
INDIRECT = '''protocol Feature { associatedtype Result; var value: Result { get }; func reduce() -> Result }
extension Feature { func reduce() -> Result { value } }
func send<R: Feature>(_ feature: R) -> Int where R.Result == Int { feature.reduce() }
'''
COMBINED = '''protocol Feature {
    associatedtype Result
    var value: Result { get }
    func reduce(_ state: inout Int, action: Int) -> Result
}
extension Feature {
    func reduce(_ state: inout Int, action: Int) -> Result { state += action; return value }
}
func send<R: Feature>(_ feature: R) -> Int where R.Result == Int {
    var state = 0
    return feature.reduce(&state, action: 1)
}
'''
VARIANTS = {
    'separate': (SIMPLE, 'send(Sharing())'), 'direct': (SIMPLE, 'Sharing().value'),
    'notes': (SIMPLE, 'send(Notes())'), 'unknown': (SIMPLE, 'unknown(Sharing())'),
    'argument': (ARGUMENT, 'send(Sharing())'), 'inout': (INOUT, 'send(Sharing())'),
    'indirect': (INDIRECT, 'send(Sharing())'), 'combined': (COMBINED, 'send(Sharing())'),
    'combinedNotes': (COMBINED, 'send(Notes())'),
}
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--tool', required=True, type=Path)
p.add_argument('--destination', required=True)
p.add_argument('--output', required=True, type=Path)
p.add_argument('--variants', nargs='+', choices=VARIANTS, default=list(VARIANTS))
a = p.parse_args()
tool = a.tool.resolve(strict=True)
work = Path(tempfile.mkdtemp(prefix='impact-generic-dispatch-')).resolve()
ledger = dict(toolSHA256=hashlib.sha256(tool.read_bytes()).hexdigest(), destination=a.destination,
              xcode=subprocess.check_output(['xcodebuild', '-version'], text=True).strip(),
              toolchain=subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).strip(), variants={})
for variant in a.variants:
    destination_id = next((part.split('=', 1)[1] for part in a.destination.split(',') if part.strip().startswith('id=')), None)
    if destination_id:
        for action in ['terminate', 'uninstall']:
            subprocess.run(['xcrun', 'simctl', action, destination_id, 'org.example.SwiftTestSelection.CheckoutUITests.xctrunner'], capture_output=True)
    directory = work / variant
    source = directory / 'source'
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', source)
    (source / '.gitignore').write_text('.build/\n')
    common_source, sharing_body = VARIANTS[variant]
    (source / 'App/Common.swift').write_text(common_source)
    notes = source / 'App/Notes.swift'
    notes.write_text('''struct Notes: Feature { var value: Int { notesValue() } }
func notesValue() -> Int { 1 }
public func notesTitle() -> Int { send(Notes()) }
''')
    (source / 'App/Sharing.swift').write_text('''struct Sharing: Feature { var value: Int { 7 } }
public func sharingTitle() -> Int { BODY }
'''.replace('BODY', sharing_body))
    (source / 'UnitTests/ProductionTests.swift').write_text('''import Testing
import ImpactDemo
@Suite struct TitleTests {
    @Test func notes() { #expect(notesTitle() == 2) }
    @Test func sharing() { #expect(sharingTitle() == EXPECTED_SHARING) }
}
'''.replace('EXPECTED_SHARING', '2' if sharing_body == 'send(Notes())' else '7'))
    (source / 'CheckoutUITests/CheckoutUITests.swift').write_text('''import Testing
import XCTest
@MainActor @Suite struct NotesUI {
    @Test func launch() {
        let app = XCUIApplication(); app.launch()
        #expect(app.staticTexts["welcome"].waitForExistence(timeout: 5)); app.terminate()
    }
}
@MainActor @Suite struct SharingUI {
    @Test func launch() {
        let app = XCUIApplication(); app.launch()
        #expect(app.staticTexts["welcome"].waitForExistence(timeout: 5)); app.terminate()
    }
}
''')
    (source / '.swift-test-selection.json').write_text(json.dumps(dict(version=1, sourceLocationPolicy='diagnosticLineColumn', runtimeDependencyPolicy='declared', features=[
        dict(name='notes', sources=['App/Notes.swift'], tests=['CheckoutUITests/NotesUI']),
        dict(name='sharing', sources=['App/Sharing.swift'], tests=['CheckoutUITests/SharingUI'])])))
    calls = directory / 'calls.jsonl'
    calls.write_text('')
    wrapper = directory / 'bin'
    wrapper.mkdir()
    executable = wrapper / 'xcodebuild'
    executable.write_text("#!/usr/bin/env python3\nimport json,os,sys\nwith open(os.environ['IMPACT_CALLS'],'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')\nos.execv(os.environ['IMPACT_XCODE'],[os.environ['IMPACT_XCODE'],*sys.argv[1:]])\n")
    executable.chmod(0o755)
    env = dict(os.environ, PATH=str(wrapper) + os.pathsep + os.environ['PATH'], IMPACT_CALLS=str(calls),
               IMPACT_XCODE=subprocess.check_output(['xcrun', '--find', 'xcodebuild'], text=True).strip())
    def run(command):
        result = subprocess.run(list(map(str, command)), cwd=source, env=env, text=True, capture_output=True)
        if result.returncode:
            (directory / 'failure.log').write_text(result.stdout + result.stderr)
            raise RuntimeError(f'{variant}: {command}; see {directory}/failure.log')
        return result.stdout.strip()
    def commit():
        run(['git', 'add', '.'])
        run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'Fixture'])
        return run(['git', 'rev-parse', 'HEAD'])
    run(['git', 'init', '-q'])
    base = commit()
    notes.write_text(notes.read_text().replace('{ 1 }', '{ 2 }'))
    head = commit()
    assert run(['git', 'diff', '--name-only', base, head]) == 'App/Notes.swift'
    common = ['--project', source / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', a.destination, '--strict-mappings', '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    bundle = directory / 'head-build'
    print(variant, 'capturing head', flush=True)
    report = json.loads(run([tool, 'select', *common, '--base', base, '--head', head, '--merge-base', '--head-only', '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle, '--format', 'json']))
    (directory / 'report.json').write_text(json.dumps(report, indent=2))
    crosses = sharing_body == 'send(Notes())' or variant == 'unknown'
    units = ['UnitTests/TitleTests/notes()']
    mapped = ['CheckoutUITests/NotesUI/launch()']
    if crosses:
        units.append('UnitTests/TitleTests/sharing()')
        mapped.append('CheckoutUITests/SharingUI/launch()')
    evidence = [e for e in report['explanations'] if e['kind'] in ['dependency', 'explicitMapping']]
    assert sorted({e['test'] for e in evidence if e['kind'] == 'dependency' and e['test'].startswith('UnitTests/')}) == units, evidence
    assert sorted({e['test'] for e in evidence if e['kind'] == 'explicitMapping'}) == mapped, evidence
    if variant == 'unknown':
        sharing_evidence = [e for e in evidence if e['test'] in ['UnitTests/TitleTests/sharing()', 'CheckoutUITests/SharingUI/launch()']]
        assert sharing_evidence and all('unresolved generic dispatch' in e['reason'] for e in sharing_evidence), sharing_evidence
    else:
        assert not any('unresolved generic dispatch' in e['reason'] for e in evidence), evidence
    events = report['analysisEvents']
    assert not any(e['phase'] == 'compilerReplay' for e in events), events
    assert all(e['revision'] == head for e in events if e['phase'] in ['build', 'captureConsumption']), events
    assert sum(e['phase'] == 'captureConsumption' for e in events) == 3, events
    capture_calls = [json.loads(line) for line in calls.read_text().splitlines()]
    assert sum('build-for-testing' in call and '-showBuildSettings' not in call for call in capture_calls) == 1
    assert not any('-only-testing' in arg for call in capture_calls for arg in call)
    # These independent fallbacks must survive improved static precision.
    codes = {d['code'] for d in report['diagnostics']}
    assert {'head_only_runtime_uncertainty', 'head_only_test_host', 'swift_testing_discovery_effects'} <= codes, codes
    expected = sorted(['UnitTests/TitleTests/notes()', 'UnitTests/TitleTests/sharing()', 'CheckoutUITests/NotesUI/launch()', 'CheckoutUITests/SharingUI/launch()'])
    assert report['selectedTests'] == expected, report['selectedTests']
    graph = bundle / 'head-graph.json'
    verify = run([tool, 'verify-build', *common, '--report', directory / 'report.json', '--head-graph', graph])
    ledger['variants'][variant] = dict(base=base, head=head, sharingBody=sharing_body, retainedBundle=str(bundle),
        selectedTests=report['selectedTests'], unitDependencies=units, explicitMappings=mapped, explanations=evidence,
        diagnostics=report['diagnostics'], capturedHeadBuilds=1, captureConsumptionModules=3, baseCompilerBuilds=0,
        compilerReplays=0, verifyBuild=verify, graphSHA256=hashlib.sha256(graph.read_bytes()).hexdigest())
    a.output.write_text(json.dumps(ledger, indent=2) + '\n')
    print(variant, 'dependencies:', units, 'mappings:', mapped, 'verified', flush=True)
print('Retained captures:', work)
