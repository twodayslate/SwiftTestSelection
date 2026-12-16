#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Verify selection, compiler binding and filtered execution of UI tests on Xcode 27.3 or later."""
import argparse
from saved_graph import read_graph
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
TEST_FILE = 'CheckoutUITests/CheckoutUITests.swift'
SWIFT_TEST = 'CheckoutUITests/SwiftTestingUIRunner/showsWelcome()'
FIRST_UI = 'CheckoutUITests/SharingUITests/testShareSheet()'
UI_SUITE = '''
import Testing
import XCUIAutomation

struct SwiftTestingUIRunner {
    @MainActor @Test func showsWelcome() {
        let app = XCUIApplication()
        app.launch()
        #expect(app.staticTexts["welcome"].waitForExistence(timeout: 9))
    }
}
'''


# Model a migrated UI target with a shared support class and per-case cleanup.
MIGRATED_SUITE = '''
import Testing
import XCUIAutomation

struct Session: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing body: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await body() }
        try await runCase(body)
    }

    @MainActor private func runCase(_ body: @Sendable () async throws -> Void) async throws {
        defer { XCUIApplication().terminate() }
        try await body()
    }
}

@MainActor class UISupport {
    func assertSharingScreen(timeout: Double) {
        let app = XCUIApplication()
        app.launch()
        #expect(app.staticTexts["welcome"].waitForExistence(timeout: timeout))
    }
}

@MainActor @Suite(.serialized, Session())
final class SharingUITests: UISupport {
    @Test func testShareSheet() {
        assertSharingScreen(timeout: 5)
    }
    @Test func testShareLink() {
        assertSharingScreen(timeout: 5)
    }
    @Test func testOutsidePlan() { Issue.record("Disabled by the test plan") }
}
'''


def configure_migrated_ui(source, identifiers):
    plan = source / 'AllTests.xctestplan'
    settings = json.loads(plan.read_bytes())
    target, = [t for t in settings['testTargets'] if t['target']['name'] == 'CheckoutUITests']
    target['selectedTests'] = {'suites': [{'name': 'SharingUITests',
                                         'testFunctions': [test.split('/')[-1] for test in identifiers]}]}
    plan.write_text(json.dumps(settings))
    mapping = source / '.swift-test-selection.json'
    config = json.loads(mapping.read_bytes())
    config['fixtures']['sharing'] = identifiers
    config['features'] = [feature for feature in config['features'] if feature['name'] == 'sharing']
    mapping.write_text(json.dumps(config))
    (source / TEST_FILE).write_text(MIGRATED_SUITE)


def verify_binding(graph, identifier, source_path, swift_testing):
    target, suite, method = identifier.split('/')
    dependencies = graph['dependencies']
    module = graph['modules'][target]
    roots = [dependencies['functions'][symbol] for symbol in dependencies['tests'][identifier]]
    entries = [node['id'] for node in roots if node['module'] == module and node['name'] == suite + '.' + method
               and any(region['path'] == source_path for region in node['regions'])]
    assert len(entries) == 1, (identifier, entries)
    if swift_testing:
        assert entries[0] in dependencies['swiftTestingEntryRoots'][identifier], identifier
        registered = dependencies.get('swiftTestingRegisteredFactories', {}).get(module, [])
        assert registered, (identifier, 'missing compiler registration inventory')
        factories = [node for node in roots if node['module'] == module and node['id'] in registered
                     and any(symbol.startswith('$s7Testing4TestV10__function') for symbol in node.get('compilerReferences', []))]
        assert len(factories) == 1, (identifier, 'expected one bound Swift Testing factory')


def passed_cases(bundle, selected):
    def result(kind):
        return json.loads(subprocess.check_output(
            ['xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', bundle]))
    summary = result('summary')
    assert (summary['passedTests'], summary['failedTests'], summary['skippedTests']) == (len(selected), 0, 0), summary
    nodes = [(root, None) for root in result('tests')['testNodes']]
    cases = []
    while nodes:
        node, target = nodes.pop()
        if node['nodeType'].lower().endswith('test bundle'):
            target = node['name']
        nodes.extend((child, target) for child in node.get('children', []))
        if node['nodeType'] == 'Test Case':
            assert target and node['result'] == 'Passed', node
            cases.append(target + '/' + node['nodeIdentifier'])
    assert sorted(cases) == sorted(selected), (cases, selected)
    return sorted(cases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--tool', type=Path, default=ROOT / '.build/release/swift-test-impact')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--control', choices=['swift-testing-unit', 'hostless-swift-testing-unit', 'xctest-ui',
                                             'swift-testing-ui', 'missing-macro-inventory'],
                        help='Compare unit hosts or run two UI methods using the same framework.')
    args = parser.parse_args()
    missing_inventory = args.control == 'missing-macro-inventory'
    migrated = args.control == 'swift-testing-ui' or missing_inventory
    tool = args.tool.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix='swift-testing-ui-') as scratch:
        work = Path(scratch).resolve()
        source = work / 'fixture'
        shutil.copytree(ROOT / 'Fixtures/XcodeUITests', source, ignore=shutil.ignore_patterns('.build', 'xcuserdata'))

        def run(*cmd):
            return subprocess.check_output(cmd, text=True, cwd=source).strip()

        def commit(message):
            run('git', 'add', '.')
            run('git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', message)
            return run('git', 'rev-parse', 'HEAD')

        other, other_path = SWIFT_TEST, TEST_FILE
        suite = UI_SUITE
        old, new = 'waitForExistence(timeout: 9)', 'waitForExistence(timeout: 10)'
        if args.control in ('swift-testing-unit', 'hostless-swift-testing-unit'):
            other = 'UnitTests/SwiftTestingUnitControl/sharingTitleIsShort()'
            other_path = 'UnitTests/ProductionTests.swift'
            suite = '''
import Testing
struct SwiftTestingUnitControl {
    @Test func sharingTitleIsShort() { #expect(sharingTitle().count < 9) }
}
'''
            old, new = 'sharingTitle().count < 9', 'sharingTitle().count < 10'
            if args.control == 'hostless-swift-testing-unit':
                # LLVM coverage installs a process initializer before test discovery.
                plan = source / 'AllTests.xctestplan'
                settings = json.loads(plan.read_bytes())
                settings['defaultOptions']['codeCoverage'] = False
                plan.write_text(json.dumps(settings))
                project = source / 'ImpactDemo.xcodeproj/project.pbxproj'
                contents = plistlib.loads(project.read_bytes())
                unit_settings, = [obj['buildSettings'] for obj in contents['objects'].values()
                                  if obj.get('buildSettings', {}).get('PRODUCT_BUNDLE_IDENTIFIER')
                                  == 'org.example.SwiftTestSelection.UnitTests']
                for key in ('TEST_HOST', 'TEST_HOST[sdk=macosx*]', 'BUNDLE_LOADER'):
                    del unit_settings[key]
                project.write_bytes(plistlib.dumps(contents, sort_keys=False))
                # A hostless bundle cannot resolve calls into the application.
                (source / other_path).write_text('''import XCTest
final class ProductionTests: XCTestCase {
    func testSharing() {}
    func testNotes() {}
}
private func sharingTitle() -> String { "Sharing" }
''')
        elif args.control == 'xctest-ui' or migrated:
            other = 'CheckoutUITests/SharingUITests/testShareLink()'
            if migrated:
                configure_migrated_ui(source, [FIRST_UI, other])
                if missing_inventory:
                    # A scoped import prevents ordinary module lookup in both revisions.
                    path = source / TEST_FILE
                    path.write_text('import class Foundation.NSObject\n' + path.read_text())
            suite = ''
            old = 'func testShareLink() {\n        assertSharingScreen(timeout: 5)'
            new = old.replace('5)', '6)')
        else:
            mapping = source / '.swift-test-selection.json'
            config = json.loads(mapping.read_bytes())
            config['fixtures']['sharing'].append(other)
            mapping.write_text(json.dumps(config))

        first_body = 'func testShareSheet() {\n        assertSharingScreen(timeout: 5)'
        edits = {FIRST_UI: (TEST_FILE, first_body, first_body.replace('5)', '6)')),
                 other: (other_path, old, new)}
        original = {name: (source / name).read_text() for name in {TEST_FILE, other_path}}
        original[other_path] += suite

        def revision(edited, message):
            files = original.copy()
            for identifier in edited:
                name, before, after = edits[identifier]
                assert files[name].count(before) == 1, (name, before)
                files[name] = files[name].replace(before, after)
            for name, text in files.items():
                (source / name).write_text(text)
            return commit(message)

        run('git', 'init', '-q')
        base = revision([], 'Original tests')
        # All three bases are ancestors of the same compiled head. Each single
        # comparison differs from that head in exactly one method body.
        single_bases = {other: revision([FIRST_UI], 'Edit only the first UI method'),
                        FIRST_UI: revision([other], 'Edit only the other method')}
        head = revision(edits, 'Edit both methods')
        common = ['--project', 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--configuration', 'Debug',
                  '--test-plan', 'AllTests', '--destination', args.destination, '--strict-mappings']
        report_file = work / 'report.json'
        retained = work / 'retained'
        print('Selecting tests and retaining the head build', flush=True)
        try:
            run(tool, 'select', *common, '--base', base, '--head', head, '--head-only', '--merge-base',
                '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', retained,
                '--format', 'json', '--output', report_file)
        except subprocess.CalledProcessError:
            for build_log in (retained / 'build.log', retained / 'SILCapture/build.log'):
                if not build_log.exists():
                    continue
                for line in build_log.read_text(errors='replace').splitlines():
                    if 'error:' in line:
                        print(line, file=sys.stderr)
            raise
        report = json.loads(report_file.read_bytes())
        graph_file = retained / 'head-graph.json'
        verified = json.loads(run(tool, 'verify-build', *common, '--report', report_file, '--head-graph', graph_file))
        graph = read_graph(tool, graph_file)
        linked = graph['dependencies'].get('swiftTestingFactoriesByTarget') or {}
        if args.control == 'hostless-swift-testing-unit':
            assert linked.get('UnitTests'), 'Expected linked factory inventory for the hostless unit bundle'
        elif args.control == 'swift-testing-unit':
            assert 'UnitTests' not in linked, 'Unexpected closed discovery inventory for the application host'
        if migrated:
            assert sorted(test for test in graph['tests'] if test.startswith('CheckoutUITests/')) == sorted(edits)
        if migrated or args.control is None:
            module = graph['modules']['CheckoutUITests']
            inventory = graph['buildArtifact'].get('macroDeclarations') or {}
            if missing_inventory:
                assert module not in inventory.get('namesByModule', {})
                assert any(d['code'] == 'attached_macro_inputs' for d in report['diagnostics'])
            else:
                assert inventory.get('version') == 3, 'Expected implementation-checked macro inventory'
                for field in ('namesByModule', 'testingOnly'):
                    assert {'Test', 'Suite', 'expect', 'require'} <= set(inventory[field][module]), (field, module)
                assert not any(d['code'] == 'attached_macro_inputs' for d in report['diagnostics'])
        phases = [event['phase'] for event in report['analysisEvents']]
        assert phases.count('build') == 1 and 'compilerReplay' not in phases
        assert report['baseRevision'] == base and report['headRevision'] == graph['buildArtifact']['revision'] == head
        assert report['buildArtifactID'] == verified['buildArtifactID']
        assert report['selectedTests'] == verified['selectedTests']
        combined = sorted(graph['tests']) if missing_inventory else sorted(edits)
        assert report['totalTests'] > 2 and report['selectedTests'] == combined, (
            report['selectedTests'], [(d['code'], d.get('message')) for d in report['diagnostics']])
        coverage = report['uiMappingCoverage']
        assert not any(coverage[key] for key in ['unmappedTests', 'unmatchedSelectors', 'unresolvedBoundaries']), coverage
        filters = {flag.removeprefix('-only-testing:'): flag for flag in verified['onlyTestingArguments']}
        assert set(filters) == set(verified['selectedTests'])
        executed, individual = {}, {}
        for identifier, single_base in single_bases.items():
            single_file = work / (identifier.split('/')[1] + '-' + identifier.split('/')[-1] + '.json')
            start = time.monotonic()
            run(tool, 'select', *common, '--base', single_base, '--head', head, '--head-only', '--merge-base',
                '--head-graph', graph_file, '--format', 'json', '--output', single_file)
            selection_seconds = time.monotonic() - start
            single = json.loads(single_file.read_bytes())
            verified_single = json.loads(run(tool, 'verify-build', *common, '--report', single_file, '--head-graph', graph_file))
            assert single['baseRevision'] == single_base and single['headRevision'] == head
            assert single['buildArtifactID'] == verified_single['buildArtifactID'] == verified['buildArtifactID']
            positives = {entry['test'] for entry in single['explanations'] if entry['kind'] != 'fallback'}
            assert positives == {identifier}, (identifier, single['explanations'])
            expected = [identifier]
            swift_target = other.split('/', 1)[0]
            if migrated:
                expected = combined
                assert any(d['code'] == 'attached_macro_inputs' for d in single['diagnostics']) == missing_inventory
                discovery, = [d['fallback'] for d in single['diagnostics'] if d['code'] == 'swift_testing_discovery_effects']
                assert discovery['uncertaintyOnlyTests'] == sorted(set(edits) - positives)
                assert discovery['overlappingPositiveTests'] == [identifier]
                assert any('Runtime trait and scoping callback effects' in d['message'] for d in single['diagnostics'])
            elif identifier == FIRST_UI and args.control != 'xctest-ui' and swift_target not in linked:
                # Application and UI runner hosts can load registrations before filtering.
                discovery, = [d['fallback'] for d in single['diagnostics'] if d['code'] == 'swift_testing_discovery_effects']
                assert discovery['uncertaintyOnlyTests'] == [other] and not discovery['overlappingPositiveTests']
                expected = sorted([identifier, other])
            assert single['selectedTests'] == verified_single['selectedTests'] == expected, (identifier, single['explanations'])
            phases = [event['phase'] for event in single['analysisEvents']]
            assert 'build' not in phases and 'compilerReplay' not in phases, phases
            assert verified_single['onlyTestingArguments'] == [filters[test] for test in expected]
            assert filters[identifier] == '-only-testing:' + identifier
            individual[identifier] = dict(base=single_base, selected=expected, positives=sorted(positives),
                                          phases=phases, selectionSeconds=selection_seconds,
                                          fallbackCodes=sorted({d['code'] for d in single['diagnostics'] if d.get('fallback')}))
            swift_testing = migrated or (identifier == other and args.control != 'xctest-ui')
            verify_binding(graph, identifier, edits[identifier][0], swift_testing)
            print('Executing ' + ', '.join(expected), flush=True)
            bundle = single_file.with_suffix('.xcresult')
            start = time.monotonic()
            subprocess.run(['xcodebuild', 'test-without-building', '-xctestrun', verified_single['xctestrun'],
                            '-destination', args.destination, '-parallel-testing-enabled', 'NO', *verified_single['onlyTestingArguments'],
                            '-resultBundlePath', bundle], cwd=source, check=True)
            individual[identifier]['executionSeconds'] = time.monotonic() - start
            passed = passed_cases(bundle, verified_single['selectedTests'])
            individual[identifier]['executed'] = passed
            # Keep the per-method result used by existing report readers.
            executed[identifier] = identifier.split('/', 1)[1]
        args.output.write_text(json.dumps(dict(toolchain=run('xcodebuild', '-version'),
            buildID=verified['buildArtifactID'], selectedTests=report['selectedTests'], totalTests=report['totalTests'],
            control=args.control, head=head, individual=individual, diagnostics=report['diagnostics'], executed=executed), indent=2) + '\n')


if __name__ == '__main__':
    main()
