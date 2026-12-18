#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Issue #131: one retained head build per scope, exact selection and verification."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BODIES = {
    'scalar': 'try await Scope.$value.withValue(1) { try await run() }',
    'forwarding': 'defer { runtimeHook() }; try await run()',
    'shared-defer': 'defer { shared += 1 }; try await run()',
    'callback-state': 'try await Scope.$value.withValue(1) { shared += 1; try await run() }',
    'directory': '''let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Scope.$value.withValue(directory) { try await run() }''',
}
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--tool', type=Path, required=True)
p.add_argument('--destination', required=True)
p.add_argument('--output', type=Path, required=True)
p.add_argument('--variants', nargs='+', choices=BODIES, default=list(BODIES))
a = p.parse_args()
tool = a.tool.resolve(strict=True)
work = Path(tempfile.mkdtemp(prefix='impact-tasklocal-')).resolve()
ledger = dict(toolSHA256=hashlib.sha256(tool.read_bytes()).hexdigest(), destination=a.destination,
              toolchain=subprocess.check_output(['xcrun', 'swiftc', '--version'], text=True).strip(),
              xcode=subprocess.check_output(['xcodebuild', '-version'], text=True).strip(),
              retainedRoot=str(work), variants={})
for variant in a.variants:
    # Enumeration can leave its runner alive briefly. Stop only this fixture's
    # runner before installing the next source variant on the same simulator.
    destination_id = next((part.split('=', 1)[1] for part in a.destination.split(',') if part.strip().startswith('id=')), None)
    if destination_id:
        for action in ['terminate', 'uninstall']:
            subprocess.run(['xcrun', 'simctl', action, destination_id, 'org.example.SwiftTestSelection.CheckoutUITests.xctrunner'], capture_output=True)

    directory = work / variant
    source = directory / 'source'
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', source)
    (source / '.gitignore').write_text('.build/\n')
    project = source / 'ImpactDemo.xcodeproj/project.pbxproj'
    model = plistlib.loads(project.read_bytes())
    objects = model['objects']
    ref, build = '131000000000000000000001', '131000000000000000000002'
    objects[ref] = dict(isa='PBXFileReference', lastKnownFileType='sourcecode.swift', path='UnitTests/RuntimeScope.swift', sourceTree='<group>')
    objects[build] = dict(isa='PBXBuildFile', fileRef=ref)
    objects[objects[model['rootObject']]['mainGroup']]['children'].append(ref)
    unit = next(obj for obj in objects.values() if obj.get('isa') == 'PBXNativeTarget' and obj.get('name') == 'UnitTests')
    phase = next(objects[key] for key in unit['buildPhases'] if objects[key]['isa'] == 'PBXSourcesBuildPhase')
    phase['files'].append(build)
    for obj in objects.values():
        settings = obj.get('buildSettings', {})
        if settings.get('PRODUCT_BUNDLE_IDENTIFIER') == 'org.example.SwiftTestSelection.UnitTests':
            for key in list(settings):
                if key.startswith('TEST_HOST') or key == 'BUNDLE_LOADER': settings[key] = ''
    project.write_bytes(plistlib.dumps(model))
    declaration = '@TaskLocal static var value: URL? = nil' if variant == 'directory' else '@TaskLocal static var value = 0'
    scope = '''import Foundation
import Testing
nonisolated(unsafe) var shared = 0
enum Scope { DECLARATION }
func runtimeHook() {}
struct Marker: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }
    func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await run(); return }
        try await forward(run)
    }
    private func forward(_ run: @Sendable () async throws -> Void) async throws { BODY }
}
@Suite(Marker()) struct Scoped { @Test func one() { #expect(true) } }
'''.replace('DECLARATION', declaration).replace('BODY', BODIES[variant])
    (source / 'UnitTests/RuntimeScope.swift').write_text(scope)
    entry = source / 'UnitTests/ProductionTests.swift'
    entry.write_text('import Testing\n@Suite struct Other { @Test func two() { #expect(true, "before") } }\n')
    (source / 'CheckoutUITests/CheckoutUITests.swift').write_text('import Testing\n@Suite struct Smoke { @Test func smoke() { #expect(true) } }\n')
    (source / '.swift-test-selection.json').write_text(json.dumps(dict(version=1, sourceLocationPolicy='diagnosticLineColumn', runtimeDependencyPolicy='declared', features=[dict(name='notes', sources=['App/Notes.swift'], tests=['CheckoutUITests/Smoke'])])))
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
    entry.write_text(entry.read_text().replace('"before"', '"after"'))
    head = commit()
    assert run(['git', 'diff', '--name-only', base, head]) == 'UnitTests/ProductionTests.swift'
    common = ['--project', source / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', a.destination, '--strict-mappings', '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    bundle = directory / 'head-build'
    print(variant, 'capturing head', flush=True)
    start = time.monotonic()
    report = json.loads(run([tool, 'select', *common, '--base', base, '--head', head, '--head-only', '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle, '--format', 'json']))
    elapsed = time.monotonic() - start
    (directory / 'report.json').write_text(json.dumps(report, indent=2))
    graph_path = bundle / 'head-graph.json'
    audit = json.loads(run([tool, 'runtime-audit', '--graph', graph_path]))
    (directory / 'runtime.json').write_text(json.dumps(audit, indent=2))
    expected = ['CheckoutUITests/Smoke/smoke()', 'UnitTests/Other/two()']
    supported = variant in ['scalar', 'forwarding']
    if not supported: expected.append('UnitTests/Scoped/one()')
    events = report['analysisEvents']
    assert not any(event['phase'] == 'compilerReplay' for event in events), events
    assert all(event['revision'] == head for event in events if event['phase'] in ['build', 'captureConsumption']), events
    assert sum(event['phase'] == 'captureConsumption' for event in events) == 3, events
    assert report['selectedTests'] == expected, (variant, report['selectedTests'])
    assert any(d['code'] == 'swift_testing_discovery_effects' and d['tests'] == ['CheckoutUITests/Smoke/smoke()'] for d in report['diagnostics']), report['diagnostics']
    scopes = {key: value for key, value in audit['callbacks'].items() if value['scope'] and 'Marker' in key}
    assert scopes and all(value['supported'] == supported for value in scopes.values()), scopes
    assert not audit['graphDiagnostics'], audit['graphDiagnostics']
    assert not audit['runtimeInventory']['diagnostics'], audit['runtimeInventory']
    assert not audit['runtimeInventory']['unavailableModules'] and not audit['runtimeInventory']['unavailableTargets'], audit['runtimeInventory']
    capture_calls = [json.loads(line) for line in calls.read_text().splitlines()]
    assert sum('build-for-testing' in call and '-showBuildSettings' not in call for call in capture_calls) == 1
    assert not any('-only-testing' in arg for call in capture_calls for arg in call)
    verify = run([tool, 'verify-build', *common, '--report', directory / 'report.json', '--head-graph', graph_path])
    ledger['variants'][variant] = dict(retainedBundle=str(bundle), destination=a.destination, captureConsumptionModules=3, base=base, head=head, selectedTests=report['selectedTests'], diagnostics=report['diagnostics'], scopeCallbacks={key: dict(supported=value['supported'], continuationPathsBounded=value['continuationPathsBounded'], evidenceCount=len(value['evidence']), truncated=value['truncated']) for key, value in scopes.items()},
        runtimeInventory=audit['runtimeInventory'], graphDiagnostics=audit['graphDiagnostics'],
        unavailableTargets=audit['runtimeInventory']['unavailableTargets'], unavailableModules=audit['runtimeInventory']['unavailableModules'],
        graphSHA256=hashlib.sha256(graph_path.read_bytes()).hexdigest(), scopeSHA256=hashlib.sha256(scope.encode()).hexdigest(),
        capturedHeadBuilds=1, baseCompilerBuilds=0, compilerReplays=0, verifyBuild=verify, captureAndSelectionSeconds=elapsed)
    a.output.write_text(json.dumps(ledger, indent=2) + '\n')
    print(variant, expected, 'verified', flush=True)
print('Retained captures:', work)
