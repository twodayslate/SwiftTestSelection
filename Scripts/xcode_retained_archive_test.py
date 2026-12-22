#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""One head capture: compare compact/JSON selection, scopes, review and execution."""
import argparse
import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def executed_cases(bundle, selected):
    def result(kind):
        return json.loads(subprocess.check_output([
            'xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', str(bundle),
        ]))
    summary = result('summary')
    assert (summary['passedTests'], summary['failedTests'], summary['skippedTests']) == (len(selected), 0, 0), summary
    nodes = [(node, None) for node in result('tests')['testNodes']]
    cases = []
    while nodes:
        node, target = nodes.pop()
        if node['nodeType'].lower().endswith('test bundle'):
            target = node['name']
        nodes.extend((child, target) for child in node.get('children', []))
        if node['nodeType'] == 'Test Case':
            assert target and node['result'] == 'Passed', node
            cases.append(target + '/' + node['nodeIdentifier'])
    assert sorted(cases) == selected, (cases, selected)
    return sorted(cases)


p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--tool', type=Path, required=True)
p.add_argument('--destination', required=True)
p.add_argument('--output', type=Path, required=True)
p.add_argument('--keep-work', action='store_true')
p.add_argument('--testing-runtime', action='store_true', help='Use guarded/deferred scope forwarding, scalar-array arguments and an unrelated entry edit')
p.add_argument('--baseline-tool', type=Path, help='Compare the saved head graph with this pre-runtime-proof tool')
a = p.parse_args()
tool = a.tool.resolve(strict=True)
directory = Path(tempfile.mkdtemp(prefix='impact-retained-archive-')).resolve()
source = directory / 'source'
try:
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', source)
    (source / '.gitignore').write_text('.build/\n')
    mapping = source / '.swift-test-selection.json'
    policy = json.loads(mapping.read_text())
    policy.update(sourceLocationPolicy='diagnosticLineColumn', runtimeDependencyPolicy='declared')
    mapping.write_text(json.dumps(policy))
    if a.testing_runtime:
        # This positive control owns a hostless process. App-hosted bundles
        # keep their existing open discovery inventory and separate fallback.
        project = source / 'ImpactDemo.xcodeproj/project.pbxproj'
        model = plistlib.loads(project.read_bytes())
        for obj in model['objects'].values():
            settings = obj.get('buildSettings', {})
            if settings.get('PRODUCT_BUNDLE_IDENTIFIER') == 'org.example.SwiftTestSelection.UnitTests':
                for key in list(settings):
                    if key.startswith('TEST_HOST') or key == 'BUNDLE_LOADER':
                        settings[key] = ''
        project.write_bytes(plistlib.dumps(model))
        (source / 'UnitTests/ProductionTests.swift').write_text('''import Testing
struct Marker: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }
    func prepare(for test: Test) async throws { runtimeHook() }
    func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await run(); return }
        try await forward(run)
    }
    private func forward(_ run: @Sendable () async throws -> Void) async throws {
        defer { runtimeHook() }
        try await run()
    }
}
func runtimeHook() {}
@Suite(Marker()) struct Scoped { @Test(arguments: [true]) func one(_ value: Bool) { #expect(value) } }
struct Other { @Test func two() { #expect(true, "before") } }
''')

    def run(command, *, failure=False):
        result = subprocess.run(list(map(str, command)), cwd=source, env=env, text=True, capture_output=True)
        assert (result.returncode != 0) == failure, (command, result.stdout[-2000:], result.stderr[-6000:])
        return result

    env = dict(os.environ)
    def git(*args):
        return run(['git', *args]).stdout.strip()

    def commit():
        git('add', '.')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'Fixture')
        return git('rev-parse', 'HEAD')

    git('init', '-q'); base = commit()
    unit, ui = 'UnitTests/ProductionTests.swift', 'CheckoutUITests/CheckoutUITests.swift'
    file = source / unit
    file.write_text(file.read_text().replace('"before"', '"after"') if a.testing_runtime else
                    file.read_text().replace('XCTAssertEqual(sharingTitle(), "Sharing")',
                                             'XCTAssertEqual(sharingTitle(), "Sharing", "archive")'))
    file = source / ui
    if not a.testing_runtime:
        file.write_text(file.read_text().replace('assertSharingScreen(timeout: 5)', 'assertSharingScreen(timeout: 6)', 1))
    head = commit()
    scopes = directory / 'scopes.json'
    scopes.write_text(json.dumps(dict(version=1, scopes=[dict(name='unit', paths=[unit], excludedTestEntries=[]),
                                                       dict(name='ui', paths=[] if a.testing_runtime else [ui], excludedTestEntries=[])])))
    wrapper = directory / 'bin'; wrapper.mkdir()
    calls = directory / 'calls.jsonl'; calls.write_text('')
    real_xcode = subprocess.check_output(['xcrun', '--find', 'xcodebuild'], text=True).strip()
    executable = wrapper / 'xcodebuild'
    executable.write_text("#!/usr/bin/env python3\nimport json,os,sys\nwith open(os.environ['IMPACT_CALLS'],'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')\nos.execv(os.environ['IMPACT_XCODE'],[os.environ['IMPACT_XCODE'],*sys.argv[1:]])\n")
    executable.chmod(0o755)
    env.update(PATH=str(wrapper) + os.pathsep + env['PATH'], IMPACT_CALLS=str(calls), IMPACT_XCODE=real_xcode)
    common = ['--project', source / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests',
              '--configuration', 'Debug', '--destination', a.destination, '--strict-mappings']
    if a.testing_runtime:
        # Coverage installs a linked initializer, an independent discovery
        # uncertainty covered by the compiled profiling negative control.
        common += ['--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    comparison = ['--base', base, '--head', head, '--head-only', '--selection-scopes', scopes, '--format', 'json']
    bundle = directory / 'head-build'
    start = time.monotonic()
    report = json.loads(run([tool, 'select', *common, *comparison, '--build-time-sil', ROOT / 'Scripts/capture-build.py',
                             '--retain-build', bundle]).stdout)
    (directory / 'capture-report.json').write_text(json.dumps(report))
    capture_seconds = time.monotonic() - start
    expected = ['UnitTests/Other/two()'] if a.testing_runtime else ['CheckoutUITests/SharingUITests/testShareSheet()', 'UnitTests/ProductionTests/testSharing()']
    assert report['selectedTests'] == expected and not report['diagnostics'], report['diagnostics']
    assert sum('build-for-testing' in c and '-showBuildSettings' not in c
               for c in map(json.loads, calls.read_text().splitlines())) == 1
    original = bundle / 'head-graph.json'
    assert original.read_bytes().startswith(b'STIGRAPH1\n')
    exported = directory / 'legacy.json'
    run([tool, 'graph', '--head-graph', original, '--output', exported])
    baseline = None
    if a.testing_runtime and a.baseline_tool:
        baseline = json.loads(run([a.baseline_tool.resolve(strict=True), 'select', *common, *comparison, '--head-graph', original]).stdout)
        assert baseline['selectedTests'] == ['UnitTests/Other/two()', 'UnitTests/Scoped/one(_:)'], baseline['selectedTests']
        assert any(d['code'] == 'head_only_unresolved_test' for d in baseline['diagnostics'])
        (directory / 'baseline-report.json').write_text(json.dumps(baseline))
    completion = json.loads((bundle / 'complete.json').read_text())
    results, reviews = {}, []
    def semantic(value):
        if isinstance(value, dict):
            return {k: semantic(v) for k, v in value.items() if k not in ['buildArtifactPath', 'analysisEvents']}
        if isinstance(value, list):
            return [semantic(v) for v in value]
        return value
    calls.write_text('')
    for name, data in [('compact', original.read_bytes()), ('json', exported.read_bytes())]:
        alternate = directory / name; alternate.mkdir()
        graph = alternate / 'head-graph.json'; graph.write_bytes(data)
        seal = dict(completion, graphDigest=hashlib.sha256(data).hexdigest())
        (alternate / 'complete.json').write_text(json.dumps(seal))
        start = time.monotonic()
        replay = json.loads(run([tool, 'select', *common, *comparison, '--head-graph', graph]).stdout)
        selection_seconds = time.monotonic() - start
        for field in ['selectedTests', 'diagnostics', 'explanations', 'fullRunReasons', 'helperBindingDecisions']:
            assert replay.get(field) == report.get(field), (name, field)
        expected_scopes = [[expected[0]], []] if a.testing_runtime else [[expected[1]], [expected[0]]]
        assert [s['report']['selectedTests'] for s in replay['selectionScopes']] == expected_scopes
        if results:
            assert semantic(replay['selectionScopes']) == semantic(results['compact']['scopes']), 'Independent scope evidence differs'
        # Exercise the shared-evidence report through the public saved-selection,
        # verification and execution APIs, using this same captured graph.
        archive_report = directory / f'{name}-report.archive'
        archive_comparison = comparison.copy()
        archive_comparison[archive_comparison.index('--format') + 1] = 'archive'
        run([tool, 'select', *common, *archive_comparison, '--head-graph', graph, '--output', archive_report])
        verified_archive = json.loads(run([tool, 'verify-build', *common, '--report', archive_report,
                                          '--head-graph', graph]).stdout)
        assert verified_archive['selectedTests'] == replay['selectedTests']
        intact = archive_report.read_bytes()
        archive_report.write_bytes(intact[:-1])
        before = calls.read_text()
        run([tool, 'run', *common, '--report', archive_report, '--head-graph', graph], failure=True)
        assert calls.read_text() == before, 'Corrupt report reached the runner'
        archive_report.write_bytes(intact)
        reports = [replay, *(s['report'] for s in replay['selectionScopes'])]
        verification_seconds = 0
        for i, value in enumerate(reports):
            path = directory / f'{name}-report-{i}.json'; path.write_text(json.dumps(value))
            start = time.monotonic()
            verified = json.loads(run([tool, 'verify-build', *common, '--report', path, '--head-graph', graph]).stdout)
            verification_seconds += time.monotonic() - start
            assert verified['selectedTests'] == value['selectedTests']
        start = time.monotonic()
        execution = run([tool, 'run', *common, '--report', archive_report, '--head-graph', graph])
        assert '** TEST EXECUTE SUCCEEDED **' in execution.stderr
        execution_seconds = time.monotonic() - start
        call = next(c for c in reversed(list(map(json.loads, calls.read_text().splitlines()))) if c[0] == 'test-without-building')
        executed = executed_cases(call[call.index('-resultBundlePath') + 1], expected)
        review = json.loads(run([tool, 'mapping-review', '--graph', graph, '--repository', source, '--base', base,
                                 '--mappings', mapping, '--selection-scopes', scopes]).stdout)
        (directory / f'{name}-review.json').write_text(json.dumps(review))
        reviews.append(review)
        if a.testing_runtime:
            # Test IDs come from this fixture's independent dependency review,
            # never from the selected report being evaluated.
            expectation = dict(version=1, baseRevision=base, headRevision=head,
                buildArtifactID=report['buildArtifactID'], graphDigest=hashlib.sha256(data).hexdigest(),
                mappingsDigest=hashlib.sha256(mapping.read_bytes()).hexdigest(), changedFiles=[unit],
                tests=['UnitTests/Other/two()'], scopes=[
                    dict(scope=dict(name='unit', paths=[unit], excludedTestEntries=[]), tests=['UnitTests/Other/two()']),
                    dict(scope=dict(name='ui', paths=[], excludedTestEntries=[]), tests=[])],
                rationale='Only Other.two changes. The scoped lifecycle and its arguments are unchanged; the UI scope is empty.')
            expectation_path = directory / f'{name}-expectations.json'
            expectation_path.write_text(json.dumps(expectation))
            accuracy_command = [tool, 'mapping-review', '--graph', graph, '--repository', source, '--base', base,
                                '--mappings', mapping, '--selection-scopes', scopes, '--expectations', expectation_path]
            accuracy = json.loads(run(accuracy_command).stdout)['selectionAccuracy']
            assert accuracy['passed'] and accuracy['primary']['falsePositives'] == [] and accuracy['primary']['falseNegatives'] == []
            for wanted, field in [([], 'falsePositives'), (['UnitTests/Other/two()', 'UnitTests/Scoped/one(_:)'], 'falseNegatives')]:
                expectation_path.write_text(json.dumps(dict(expectation, tests=wanted)))
                rejected = run(accuracy_command, failure=True)
                assert rejected.returncode == 2, rejected.stderr
                failed = json.loads(rejected.stdout)['selectionAccuracy']
                assert not failed['passed'] and failed['primary'][field], failed
            expectation_path.write_text(json.dumps(expectation))
            run([*accuracy_command, '--output', expectation_path], failure=True)
            assert json.loads(expectation_path.read_text()) == expectation, 'Accuracy output overwrote its evidence'
        results[name] = dict(bytes=len(data), selectionSeconds=selection_seconds, verificationSeconds=verification_seconds,
                             executionSeconds=execution_seconds, selectedTests=replay['selectedTests'], executedTests=executed,
                             scopes=replay['selectionScopes'])
        # Invalid completion rejects execution before invoking the runner.
        graph.write_bytes(data + b'\0')
        before = calls.read_text()
        run([tool, 'run', *common, '--report', directory / f'{name}-report-0.json', '--head-graph', graph], failure=True)
        assert calls.read_text() == before
        graph.write_bytes(data)
        print('PASS', name, 'primary/scopes/review/verification/execution/tamper', flush=True)
    assert semantic(reviews[0]) == semantic(reviews[1])
    invocations = list(map(json.loads, calls.read_text().splitlines()))
    assert not any('build-for-testing' in c for c in invocations)
    executions = [c for c in invocations if c[0] == 'test-without-building']
    assert len(executions) == 2
    assert all(sorted(x.removeprefix('-only-testing:') for x in c if x.startswith('-only-testing:')) == expected for c in executions)
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(dict(workspace=str(directory), captureSeconds=capture_seconds, headBuildCount=1,
                                       events=report['analysisEvents'], formats=results,
                                       baseline=baseline, testingRuntime=a.testing_runtime,
                                       toolSHA256=hashlib.sha256(tool.read_bytes()).hexdigest(),
                                       baselineToolSHA256=hashlib.sha256(a.baseline_tool.read_bytes()).hexdigest() if a.baseline_tool else None), indent=2) + '\n')
finally:
    if a.keep_work: print('Retained', directory, flush=True)
    else: shutil.rmtree(directory)
