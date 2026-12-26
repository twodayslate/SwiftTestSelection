#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Verify reviewed effects against one retained head and direct Git comparisons."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'Fixtures/ReviewedEffects'
UI = 'CheckoutUITests/CheckoutUITests.swift'
RESET_READER = 'CheckoutUITests/ResetReader/reset()'


def prepare(app):
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', app)
    project = app / 'ImpactDemo.xcodeproj/project.pbxproj'
    model = plistlib.loads(project.read_bytes())
    objects = model['objects']
    for obj in objects.values():
        settings = obj.get('buildSettings', {})
        if settings.get('PRODUCT_BUNDLE_IDENTIFIER') == 'org.example.SwiftTestSelection.UnitTests':
            for key in list(settings):
                if key.startswith('TEST_HOST') or key == 'BUNDLE_LOADER':
                    settings[key] = ''
    sources = [('UnitTests', 'Storage'), ('UnitTests', 'Registration'), ('CheckoutUITests', 'Session')]
    for i, (target, name) in enumerate(sources):
        path = f'{target}/{name}.swift'
        shutil.copyfile(FIXTURE / f'{name}.swift', app / path)
        ref, build = f'136{i:021}', f'137{i:021}'
        objects[ref] = dict(isa='PBXFileReference', lastKnownFileType='sourcecode.swift', path=path, sourceTree='<group>')
        objects[build] = dict(isa='PBXBuildFile', fileRef=ref)
        objects[objects[model['rootObject']]['mainGroup']]['children'].append(ref)
        unit = next(obj for obj in objects.values() if obj.get('isa') == 'PBXNativeTarget' and obj.get('name') == target)
        phase = next(objects[k] for k in unit['buildPhases'] if objects[k]['isa'] == 'PBXSourcesBuildPhase')
        phase['files'].append(build)
    project.write_bytes(plistlib.dumps(model))
    for name, path in [('StorageTests.swift', 'UnitTests/ProductionTests.swift'), ('Journeys.swift', UI),
                       ('mappings.json', '.swift-test-selection.json'), ('runner.json', 'runner.json')]:
        shutil.copyfile(FIXTURE / name, app / path)


def inject_conflicts(app):
    # Keep the pinned scopes and the literal preference and assertion calls
    # unchanged. Only the compiler can identify these project overloads.
    ui = app / UI
    source = ui.read_text().replace('element.frame.width > 0.5', '''let result = element.frame.width > 0.5
        fixtureValue = result ? 1 : 0
        return result''')
    ui.write_text(source.replace('@Test func independent()', '@MainActor @Test func independent()') + '''
extension Int {
    static func + (_ lhs: Int, _ rhs: Int) -> Int {
        MainActor.assumeIsolated {
            XCUIDevice.shared.orientation == .portrait ? lhs.addingReportingOverflow(rhs).partialValue : 0
        }
    }
}
''')
    storage = app / 'UnitTests/ProductionTests.swift'
    storage.write_text(storage.read_text() + '''
extension UserDefaults {
    func set(_ value: Int, forKey key: String) {
        UserDefaults.standard.set(NSNumber(value: value), forKey: key)
    }
}
''')


def inject_scope_conflicts(app):
    # Both extensions live outside the pinned trait files. The helper and
    # the XCTest reader reach the same preferences domain via different calls.
    ui = app / UI
    source = ui.read_text().replace('element.frame.width > 0.5', '''let result = element.frame.width > 0.5
        UserDefaults.standard.set(result, forKey: "settled")
        return result''')
    ui.write_text(source.replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "settled"))
    }''') + '''
import UIKit
extension UIDeviceOrientation {
    static func == (lhs: Self, rhs: Self) -> Bool {
        Task { @MainActor in XCUIDevice.shared.orientation = .landscapeLeft }
        return true
    }
}
''')
    storage = app / 'UnitTests/ProductionTests.swift'
    storage.write_text(storage.read_text() + '''
extension UUID {
    var uuidString: String { "shared-domain" }
}
''')


def inject_runtime_conflicts(app, run):
    storage = app / 'UnitTests/ProductionTests.swift'
    storage.write_text(storage.read_text() + '''
extension IsolatedStore {
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { nil }
}
''')
    ui = app / UI
    source = ui.read_text().replace('import XCTest', 'import UIKit\nimport XCTest')
    source = source.replace('element.frame.width > 0.5', '''let result = element.frame.width > 0.5
        UIPasteboard.general.string = result ? "yes" : "no"
        return result''')
    source = source.replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''@MainActor func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        XCTAssertNotEqual(UIPasteboard.general.string, "yes")
    }''')
    ui.write_text(source.replace('exists, "after")', '''exists, "after")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            XCUIDevice.shared.orientation = .landscapeLeft
        }'''))

    # A valid pinned reset cannot fence off work queued by another owner.
    path = 'CheckoutUITests/Session.swift'
    session = app / path
    session.write_text(session.read_text() + '''
@Suite(Portrait())
struct ResetReader {
    @MainActor @Test func reset() throws {
        XCUIDevice.shared.orientation = .portrait
        try #require(XCUIDevice.shared.orientation == .portrait)
        #expect(XCUIDevice.shared.orientation == .portrait)
    }
}
''')
    blob = run('git', 'hash-object', path)
    policy = app / '.swift-test-selection.json'
    mapping = json.loads(policy.read_text())
    mapping['fixtures']['resetReader'] = [RESET_READER]
    portrait = mapping['fixtureStates']['portrait']
    portrait['readerGroups'].append('resetReader')
    portrait['resetBeforeReadGroups'].append('resetReader')
    portrait['resetSources'] = {path: blob}
    for rule in mapping['swiftTestingScopeRules']:
        if rule['source'] == path:
            rule['sourceBlob'] = blob
        if rule['effect'] == 'portrait':
            rule['consumers'].append(RESET_READER)
    policy.write_text(json.dumps(mapping, indent=2) + '\n')


def inject_input_conflicts(app):
    ui = app / UI
    source = ui.read_text().replace('import XCTest', 'import CoreFoundation\nimport XCTest')
    source = source.replace('element.frame.width > 0.5', '''let result = element.frame.width > 0.5
        UserDefaults.standard.set(result, forKey: "settled")
        return result''')
    source = source.replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        XCTAssertFalse((CFPreferencesCopyAppValue("settled" as CFString, kCFPreferencesCurrentApplication) as? Bool) ?? false)
    }
    func testFile() throws {
        XCTAssertEqual(fixtureValue, 0)
        let source = try String(contentsOfFile: #filePath, encoding: .utf8)
        XCTAssertTrue(source.contains("frame.width > " + "0.6"))
    }''')
    ui.write_text(source)
    policy = app / '.swift-test-selection.json'
    mapping = json.loads(policy.read_text())
    mapping['helperOwnershipRules'][0]['excluding'].append('CheckoutUITests/Other/testFile()')
    policy.write_text(json.dumps(mapping, indent=2) + '\n')


def inject_task_local_conflicts(app):
    storage = app / 'UnitTests/ProductionTests.swift'
    storage.write_text(storage.read_text() + '''
extension TaskLocal {
    convenience init(forwarding value: Value) { self.init(wrappedValue: value) }
}
extension TaskLocal where Value == CaseStore? {
    convenience init(wrappedValue: CaseStore?) {
        let sibling = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CheckoutUITests/CheckoutUITests.swift")
        if let text = try? String(contentsOf: sibling, encoding: .utf8), text.contains("exists, \\"after\\"") {
            Issue.record("Task-local initializer observed the edited UI assertion")
        }
        self.init(forwarding: wrappedValue)
    }
}
''')


def inject_lifetime_conflicts(app):
    ui = app / UI
    ui.write_text(ui.read_text().replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        let erased: AnyObject = SourceProbe()
        withExtendedLifetime(erased) {}
    }''') + '''
private final class SourceProbe {
    deinit {
        if let source = try? String(contentsOfFile: #filePath, encoding: .utf8),
           !source.contains("frame.width > " + "0.6") {
            XCTFail("Deinitializer observed the helper edit")
        }
    }
}
''')


def inject_witness_conflicts(app):
    ui = app / UI
    ui.write_text(ui.read_text().replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        XCTAssertEqual(SourceEquality(), SourceEquality())
    }''') + '''
private struct SourceEquality: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        let source = (try? String(contentsOfFile: #filePath, encoding: .utf8)) ?? ""
        return source.contains("frame.width > " + "0.6")
    }
}
''')


def inject_application_conflicts(app):
    ui = app / UI
    ui.write_text(ui.read_text().replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''@MainActor func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["base"].exists)
    }'''))
    source = app / 'App/App.swift'
    source.write_text(source.read_text().replace('label.text = "Hello, checkout"', '''let sourcePath = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CheckoutUITests/CheckoutUITests.swift")
        let source = (try? String(contentsOf: sourcePath, encoding: .utf8)) ?? ""
        label.text = source.contains("frame.width > " + "0.6") ? "base" : "head"'''))


def inject_protocol_conflicts(app):
    ui = app / UI
    ui.write_text(ui.read_text().replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        _ = NSItemProvider(object: SourceProvider())
    }''') + '''
private final class SourceProvider: NSObject, NSItemProviderWriting {
    static var writableTypeIdentifiersForItemProvider: [String] {
        let source = (try? String(contentsOfFile: #filePath, encoding: .utf8)) ?? ""
        XCTAssertTrue(source.contains("frame.width > " + "0.6"), "SDK callback observed changed helper source")
        return ["public.text"]
    }
    func loadData(withTypeIdentifier typeIdentifier: String,
                  forItemProviderCompletionHandler completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress? {
        completionHandler(Data(), nil)
        return nil
    }
}
''')


def inject_inherited_conflicts(app):
    ui = app / UI
    ui.write_text(ui.read_text().replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        let transformer: ValueTransformer = SourceTransformer()
        _ = transformer.reverseTransformedValue(nil)
    }''') + '''
private final class SourceTransformer: ValueTransformer {
    override class func allowsReverseTransformation() -> Bool { true }
    override func transformedValue(_ value: Any?) -> Any? {
        let source = (try? String(contentsOfFile: #filePath, encoding: .utf8)) ?? ""
        XCTAssertTrue(source.contains("frame.width > " + "0.6"), "Inherited SDK method observed changed helper source")
        return value
    }
}
''')


def inject_folded_effects_conflicts(app):
    ui = app / UI
    source = ui.read_text().replace('element.frame.width > 0.5', '''if 0.55 > 0.6 { UserDefaults.standard.set(true, forKey: "settled") }
        return element.frame.width > 0''')
    ui.write_text(source.replace('func testUnrelated() { XCTAssertEqual(fixtureValue, 0) }', '''func testUnrelated() {
        XCTAssertEqual(fixtureValue, 0)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "settled"))
    }'''))


def case_provider_source(source):
    return source.replace('    func provideScope(', '''    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }
    func provideScope(''').replace('        guard testCase != nil else { return try await run() }\n', '')


def lifecycle(work, case_provider=False):
    package = work / 'lifecycle'
    tests = package / 'Tests/Lifecycle'
    tests.mkdir(parents=True, exist_ok=True)
    (package / 'Package.swift').write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Lifecycle", platforms: [.macOS(.v15)], targets: [.testTarget(name: "Lifecycle")])
""")
    for name in ['Storage.swift', 'StorageTests.swift', 'Session.swift', 'LifecycleTests.swift']:
        source = (FIXTURE / name).read_text()
        if case_provider and name in ('Storage.swift', 'Session.swift'):
            source = case_provider_source(source)
        (tests / name).write_text(source.replace('import XCUIAutomation', ''))
    subprocess.run(['swift', 'test', '--package-path', package], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--case-provider', action='store_true',
                        help='Check authenticated case-only providers with guardless callbacks')
    flags = parser.add_mutually_exclusive_group()
    flags.add_argument('--conflicts', action='store_const', const='consumers',
                       help='Check global storage and consumer overloads without executing the tests')
    flags.add_argument('--scope-conflicts', dest='conflicts', action='store_const', const='scopes',
                       help='Check shared preferences and scope overloads without executing the tests')
    flags.add_argument('--runtime-conflicts', dest='conflicts', action='store_const', const='runtime',
                       help='Check a nil provider, shared pasteboard and late device mutation without running tests')
    flags.add_argument('--input-conflicts', dest='conflicts', action='store_const', const='inputs',
                       help='Check source-file and Core Foundation preference readers without running tests')
    flags.add_argument('--task-local-conflicts', dest='conflicts', action='store_const', const='taskLocal',
                       help='Check a project TaskLocal constructor overload without running tests')
    flags.add_argument('--lifetime-conflicts', dest='conflicts', action='store_const', const='lifetime',
                       help='Check a source-reading deinitializer without running tests')
    flags.add_argument('--witness-conflicts', dest='conflicts', action='store_const', const='witness',
                       help='Check a source-reading comparison witness without running tests')
    flags.add_argument('--application-conflicts', dest='conflicts', action='store_const', const='application',
                       help='Check a source-reading launched app without running tests')
    flags.add_argument('--protocol-conflicts', dest='conflicts', action='store_const', const='protocol',
                       help='Check a source-reading Objective-C item-provider callback without running tests')
    flags.add_argument('--inherited-callback-conflicts', dest='conflicts', action='store_const', const='inherited',
                       help='Check a source-reading inherited Foundation callback without running tests')
    flags.add_argument('--folded-effects-conflicts', dest='conflicts', action='store_const', const='folded',
                       help='Check a historical preference write folded out of Debug SIL without running tests')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.case_provider and args.conflicts:
        parser.error('--case-provider requires a separate non-conflict fixture')
    tool = args.tool.resolve(strict=True)
    work = (args.work or Path(tempfile.mkdtemp(prefix='reviewed-effects-'))).resolve()
    print('Retained products and reports in', work, flush=True)
    if not args.conflicts:
        lifecycle(work, args.case_provider)
    app = work / 'source'
    bundle = work / 'retained'
    graph = bundle / 'head-graph.json'
    options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests',
               '--configuration', 'Debug', '--destination', args.destination, '--strict-mappings',
               '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']

    def run(*command):
        return subprocess.check_output(command, cwd=app, text=True).strip()

    if not graph.exists():
        prepare(app)
        run('git', 'init', '-q')
        if args.case_provider:
            for path in ('UnitTests/Storage.swift', 'CheckoutUITests/Session.swift'):
                file = app / path
                file.write_text(case_provider_source(file.read_text()))
            file = app / '.swift-test-selection.json'
            mapping = json.loads(file.read_text())
            for rule in mapping['swiftTestingScopeRules']:
                rule['sourceBlob'] = run('git', 'hash-object', rule['source'])
            file.write_text(json.dumps(mapping, indent=2) + '\n')
        if args.conflicts == 'runtime':
            inject_runtime_conflicts(app, run)
        elif args.conflicts == 'scopes':
            inject_scope_conflicts(app)
        elif args.conflicts == 'inputs':
            inject_input_conflicts(app)
        elif args.conflicts == 'taskLocal':
            inject_task_local_conflicts(app)
        elif args.conflicts == 'lifetime':
            inject_lifetime_conflicts(app)
        elif args.conflicts == 'witness':
            inject_witness_conflicts(app)
        elif args.conflicts == 'application':
            inject_application_conflicts(app)
        elif args.conflicts == 'protocol':
            inject_protocol_conflicts(app)
        elif args.conflicts == 'inherited':
            inject_inherited_conflicts(app)
        elif args.conflicts == 'folded':
            inject_folded_effects_conflicts(app)
        elif args.conflicts:
            inject_conflicts(app)
        variants = {
            'helper': (UI, '> 0.6', '> 0.5') if args.conflicts == 'folded' else (UI, '> 0.5', '> 0.6'),
            'historical': (UI, '> 0.5', '> 0.6'),
            'initializer': ('UnitTests/Registration.swift', '{ 4 }', '{ 3 }'),
            'cleanup': ('CheckoutUITests/Session.swift', 'timeout: 5', 'timeout: 3'),
            'storage': ('UnitTests/Storage.swift', 'withIntermediateDirectories: false', 'withIntermediateDirectories: true'),
            'runner': ('runner.json', 'exclusiveDevice', 'unknown'),
            'ui': (UI, '"after"', '"before"'),
            'head': (UI, '', '')
        }
        for name, (path, old, new) in variants.items():
            if args.conflicts and name not in ('helper', 'ui', 'head'):
                continue
            file = app / path
            original = file.read_text()
            changed = original.replace(old, new)
            if name == 'historical':
                changed = changed.replace(
                    'func testUnrelated() {', '@MainActor func testUnrelated() { _ = Support().settled(XCUIApplication());')
            assert name == 'head' or changed != original
            file.write_text(changed)
            run('git', 'add', '.')
            run('git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', name)
            (work / name).write_text(run('git', 'rev-parse', 'HEAD'))
            file.write_text(original)
        run(tool, 'select', *options, '--base', (work / 'ui').read_text(), '--head', 'HEAD', '--head-only',
            '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle,
            '--format', 'json', '--output', work / 'capture.json')
    ui = (app / UI).read_text()
    if (('func scopeProvider(' in (app / 'UnitTests/Storage.swift').read_text()) != args.case_provider or
            ('UIPasteboard.general.string' in ui) != (args.conflicts == 'runtime') or
            ('UserDefaults.standard.set(result' in ui) != (args.conflicts in ('scopes', 'inputs')) or
            ('CFPreferencesCopyAppValue' in ui) != (args.conflicts == 'inputs') or
            ('private final class SourceProbe' in ui) != (args.conflicts == 'lifetime') or
            ('private struct SourceEquality' in ui) != (args.conflicts == 'witness') or
            ('private final class SourceProvider' in ui) != (args.conflicts == 'protocol') or
            ('private final class SourceTransformer' in ui) != (args.conflicts == 'inherited') or
            ('if 0.55 > 0.6' in ui) != (args.conflicts == 'folded') or
            ('let sourcePath = URL(fileURLWithPath: #filePath)' in (app / 'App/App.swift').read_text()) != (args.conflicts == 'application') or
            ('convenience init(forwarding' in (app / 'UnitTests/ProductionTests.swift').read_text()) != (args.conflicts == 'taskLocal') or
            ('fixtureValue = result' in ui) != (args.conflicts == 'consumers')):
        parser.error('Use a different --work directory for each fixture variant')
    verified = json.loads(run(tool, 'verify-build', *options, '--report', work / 'capture.json', '--head-graph', graph))
    (work / 'verified.json').write_text(json.dumps(verified))
    if args.conflicts in ('folded', 'protocol', 'inherited'):
        decoded = work / 'decoded-head.json'
        run(tool, 'graph', '--head-graph', graph, '--format', 'json', '--output', decoded)
        dependencies = json.loads(decoded.read_text())['dependencies']
        functions = dependencies['functions']
    if args.conflicts in ('protocol', 'inherited'):
        reachable, pending = set(), list(dependencies['tests']['CheckoutUITests/Other/testUnrelated()'])
        while pending:
            symbol = pending.pop()
            if symbol in reachable:
                continue
            reachable.add(symbol)
            pending.extend(functions.get(symbol, {}).get('dependencies', []))
        if args.conflicts == 'protocol':
            assert any(n['name'] == '@nonobjc NSItemProvider.init(object:)' and symbol in reachable
                       for symbol, n in functions.items())
            reader = 'SourceProvider.writableTypeIdentifiers'
        else:
            call = 'objc_method ValueTransformer.reverseTransformedValue!foreign : (ValueTransformer) -> (Any?) -> Any?'
            assert any(call in n.get('dynamicCallSignatures', []) and symbol in reachable
                       for symbol, n in functions.items())
            reader = 'SourceTransformer.transformedValue'
        readers = {symbol for symbol, n in functions.items() if reader in n['name']}
        assert readers and readers.isdisjoint(reachable), 'The regression must exercise a missing Objective-C callback edge'
    if args.conflicts == 'folded':
        helpers = [n for n in functions.values() if n['name'] == 'Support.settled(_:)']
        assert len(helpers) == 1
        assert helpers[0]['stateAccesses'] == []
        assert helpers[0]['dynamicDeclarations'] == ['XCUIElement.frame'], helpers[0]
        # The historical write is present in Git, but absent from sealed SIL.
        assert 'if 0.55 > 0.5 { UserDefaults.standard.set(true' in run(
            'git', 'show', (work / 'helper').read_text() + ':' + UI)
    if not args.conflicts:
        subprocess.run(['xcodebuild', 'test-without-building', '-xctestrun', verified['xctestrun'],
                        '-destination', args.destination, '-only-testing:UnitTests/Recovery',
                        '-only-testing:CheckoutUITests/Journeys', '-parallel-testing-enabled', 'YES',
                        '-parallel-testing-worker-count', '2'], cwd=app, check=True)
    (work / 'audit.json').write_text(run(tool, 'runtime-audit', '--graph', graph))
    ledger = check_replays(run, tool, args.conflicts, work, graph, verified)
    ledger['caseOnlyProviders'] = args.case_provider
    args.output.write_text(json.dumps(ledger, indent=2, sort_keys=True) + '\n')


def compact(report):
    reasons = {}
    for entry in report['diagnostics']:
        reasons.setdefault(entry['code'], set()).update(entry['tests'])
    return dict(selected=report['selectedTests'],
                dependencies=sorted({e['test'] for e in report['explanations'] if e['kind'] == 'dependency'}),
                observers=sorted({e['test'] for e in report['explanations'] if e['kind'] == 'explicitMapping'}),
                reasons={k: sorted(v) for k, v in reasons.items()},
                decisions=report.get('swiftTestingReviewDecisions', []),
                helpers=report.get('helperOwnershipDecisions', []))


def check_replays(run, tool, conflicts, work, graph, verified):
    capture = json.loads((work / 'capture.json').read_text())
    assert capture['selectedTests'] == verified['selectedTests']
    assert capture['buildArtifactID'] == verified['buildArtifactID']
    events = capture['analysisEvents']
    assert [e['revision'] for e in events if e['phase'] == 'build'] == [verified['headRevision']]
    assert sum(e['phase'] == 'captureConsumption' for e in events) == 3
    assert not any(e['phase'] == 'compilerReplay' for e in events)
    ledger = dict(head=verified['headRevision'], artifact=verified['buildArtifactID'],
                  capturedModules=3, headBuilds=1, baseBuilds=0, compilerReplays=0,
                  verifiedSelection=verified['selectedTests'], comparisons={})
    empty = work / 'no-rules.json'
    empty.write_text(json.dumps(dict(version=3, features=[], sourceLocationPolicy='diagnosticLineColumn')))
    discovery = 'swift_testing_discovery_effects'
    unresolved = 'head_only_unresolved_test'
    runtime = 'head_only_runtime_uncertainty'
    other = 'CheckoutUITests/Other/testUnrelated()'
    unlisted = 'CheckoutUITests/Other/testUnlisted()'
    independent = 'CheckoutUITests/Journeys/independent()'
    callers = ['CheckoutUITests/Inherited/direct()', 'CheckoutUITests/Inherited/indirect()']
    readers = ['CheckoutUITests/Journeys/observer()', 'CheckoutUITests/Journeys/owner()']
    cases = ['UnitTests/Recovery/first()', 'UnitTests/Recovery/second()']
    registered = 'UnitTests/Registered/check()'
    swift_ui = sorted(callers + readers + [independent])
    if conflicts == 'runtime':
        swift_ui = sorted(swift_ui + [RESET_READER])
    all_ids = sorted(swift_ui + cases + [other, unlisted, registered])
    comparisons = ['ui', 'helper']
    if not conflicts:
        comparisons.extend(['historical', 'initializer', 'storage', 'cleanup', 'runner'])
    for case in comparisons:
        base = (work / case).read_text()
        paths = run('git', 'diff', '--name-only', base, 'HEAD').splitlines()
        assert len(paths) == 1
        scope = work / 'scope.json'
        scope.write_text(json.dumps(dict(version=1, scopes=[
            dict(name='regression-support', paths=paths, excludedTestEntries=[])])))
        out = work / (case + '.review.json')
        run(tool, 'mapping-review', '--graph', graph, '--repository', work / 'source', '--base', base,
            '--mappings', empty, '--selection-scopes', scope, '--output', out)
        preview = json.loads(out.read_text())['preview']
        # The retained policy is the reviewed one. The proposal removes it.
        row = dict(base=base, paths=paths)
        for key, label in [('before', 'reviewed'), ('after', 'withoutRules')]:
            report = preview[key]
            primary = compact(report)
            assert primary == compact(report['selectionScopes'][0]['report'])
            row[label] = primary
        reviewed, baseline = row['reviewed'], row['withoutRules']
        if conflicts in ('lifetime', 'witness', 'application', 'folded', 'protocol', 'inherited'):
            if case == 'ui':
                assert compact(capture) == reviewed
            else:
                helper = reviewed['helpers'][0]
                if conflicts == 'folded':
                    assert 'Conditional helper effects require base compiler evidence' in helper['reason'], helper
                else:
                    reason = helper['retainedByRuntime'][other]
                    expected = {'lifetime': 'project deinitializer', 'witness': 'unverified protocol witness',
                                'application': 'unverified runtime file inputs', 'protocol': 'Foundation callback',
                                'inherited': 'Unmodeled SDK'}[conflicts]
                    assert expected in reason, helper
                assert other not in helper['excludedFromFallback']
                assert other in reviewed['reasons'][runtime] and other in reviewed['selected']
                if conflicts in ('lifetime', 'folded'):
                    assert helper['status'] == 'unproven' and not helper['excludedFromFallback']
                else:
                    assert helper['status'] == 'applied' and independent in helper['excludedFromFallback']
                assert reviewed['selected'] == baseline['selected'] == all_ids
                assert reviewed['dependencies'] == callers
            ledger['comparisons'][case] = row
            print(case, 'retained', len(reviewed['selected']), flush=True)
            continue
        if conflicts in ('inputs', 'taskLocal'):
            decisions = {d['effect']: d for d in reviewed['decisions']}
            assert decisions['discovery']['status'] == 'applied'
            if case == 'ui':
                assert compact(capture) == reviewed
            if conflicts == 'taskLocal':
                storage = decisions['caseStorage']
                assert storage['status'] == 'unproven' and not storage['excludedFromFallback']
                assert 'Unverified TaskLocal initializer' in storage['reason'], storage
                assert set(cases).issubset(reviewed['reasons'][unresolved])
                assert set(cases).issubset(reviewed['selected'])
            elif case == 'helper':
                helper = reviewed['helpers'][0]
                file_reader = 'CheckoutUITests/Other/testFile()'
                retained = helper['retainedByRuntime']
                assert 'UserDefaults' in retained[other], helper
                assert 'source files' in retained[file_reader], helper
                assert {other, file_reader}.isdisjoint(helper['excludedFromFallback'])
                assert {other, file_reader}.issubset(reviewed['selected'])
                assert {other, file_reader}.issubset(reviewed['reasons'][runtime])
            ledger['comparisons'][case] = row
            print(case, 'retained', len(reviewed['selected']), flush=True)
            continue
        if conflicts:
            decisions = {d['effect']: d for d in reviewed['decisions']}
            assert decisions['discovery']['status'] == 'applied'
            assert reviewed['reasons'][discovery] == swift_ui
            assert reviewed['selected'] == baseline['selected']
            assert set(cases + [independent]).issubset(reviewed['reasons'][unresolved])
            if conflicts == 'runtime':
                assert RESET_READER in reviewed['reasons'][unresolved]
                failures = {'portrait': readers[1], 'applicationSession': readers[1], 'caseStorage': 'scopeProvider'}
            elif conflicts == 'scopes':
                failures = {'portrait': 'UIDeviceOrientation.==', 'applicationSession': readers[0], 'caseStorage': 'UUID.uuidString'}
            else:
                failures = {'portrait': independent, 'applicationSession': independent, 'caseStorage': cases[0]}
                assert 'SDK preference operation' in decisions['caseStorage']['reason']
                for effect in ('portrait', 'applicationSession'):
                    assert 'Unverified compiler reference' in decisions[effect]['reason']
            for effect, evidence in failures.items():
                decision = decisions[effect]
                assert decision['status'] == 'unproven' and not decision['excludedFromFallback'], decision
                assert evidence in decision['reason'], decision
            if case == 'ui':
                assert compact(capture) == reviewed
                assert reviewed['selected'] == sorted(swift_ui + cases + [registered])
            else:
                helper = reviewed['helpers'][0]
                assert reviewed['selected'] == all_ids and reviewed['dependencies'] == callers
                storage = {'scopes': 'UserDefaults', 'runtime': 'UIPasteboard', 'consumers': 'fixtureValue'}[conflicts]
                assert storage in helper['retainedByRuntime'][other]
                assert other in reviewed['observers']
                assert other in reviewed['reasons'][runtime] and other not in helper['excludedFromFallback']
            ledger['comparisons'][case] = row
            print(case, 'retained', len(reviewed['selected']), flush=True)
            continue
        if case in ('ui', 'helper'):
            assert all(d['status'] == 'applied' for d in reviewed['decisions']), reviewed['decisions']
            assert reviewed['reasons'][discovery] == swift_ui
            assert baseline['reasons'][discovery] == sorted(swift_ui + cases + [registered])
            assert set(baseline['reasons'][unresolved]) - set(reviewed['reasons'][unresolved]) == set(cases + [independent])
            assert set(readers).issubset(reviewed['observers'])
        if case == 'ui':
            assert compact(capture) == reviewed
            assert baseline['selected'] == sorted(swift_ui + cases + [registered])
            assert reviewed['selected'] == sorted(swift_ui + [registered])
            assert reviewed['dependencies'] == [readers[1]]
        elif case == 'helper':
            assert reviewed['helpers'][0]['status'] == 'applied', reviewed['helpers']
            assert baseline['selected'] == all_ids
            assert reviewed['selected'] == sorted(set(all_ids) - {other})
            assert reviewed['dependencies'] == callers
            assert unlisted in reviewed['reasons'][runtime]
            assert set(baseline['reasons'][runtime]) - set(reviewed['reasons'][runtime]) == {independent, other}
        else:
            assert reviewed['selected'] == all_ids
            if case == 'initializer':
                assert registered in reviewed['dependencies']
                assert set(cases).issubset(reviewed['reasons'][discovery])
            else:
                assert all(d['status'] == 'unproven' for d in reviewed['decisions'])
        ledger['comparisons'][case] = row
        print(case, len(baseline['selected']), 'to', len(reviewed['selected']), flush=True)
    if conflicts:
        return ledger
    # Reuse the same helper edit and captured graph for stale policy controls.
    ledger['controls'] = {}
    base = (work / 'helper').read_text()
    scope.write_text(json.dumps(dict(version=1, scopes=[
        dict(name='regression-support', paths=[UI], excludedTestEntries=[])])))
    for case in ['staleID', 'omittedCaller', 'staleReset', 'missingScope', 'runnerPin', 'inputPin', 'module', 'factory', 'observer']:
        proposal = json.loads((work / 'source/.swift-test-selection.json').read_text())
        ownership = proposal['helperOwnershipRules'][0]
        scopes = proposal['swiftTestingScopeRules']
        process = proposal['swiftTestingDiscoveryRules'][0]
        if case == 'staleID':
            ownership['excluding'][-1] = other[:-2]
        elif case == 'omittedCaller':
            ownership['callers'].pop()
        elif case == 'staleReset':
            ownership['writesFixtureState'] = ['interaction']
            proposal['fixtureStates']['interaction'] = dict(
                readerGroups=['independent'], resetBeforeReadGroups=['independent'],
                neverReadsGroups=[], resetSources={UI: '0' * 40}, rationale='Deliberately stale reset')
        elif case == 'missingScope':
            scopes.pop()
        elif case == 'runnerPin':
            scopes[1]['runnerBlob'] = '0' * 40
        elif case == 'inputPin':
            process['inputs']['UnitTests/Registration.swift'] = '0' * 40
        elif case == 'module':
            process['modules'].append('Unknown')
        elif case == 'factory':
            process['factories'].pop()
        elif case == 'observer':
            proposal['fixtures']['independent'].append(readers[0])
        policy = work / (case + '.json')
        policy.write_text(json.dumps(proposal))
        out = work / (case + '.review.json')
        run(tool, 'mapping-review', '--graph', graph, '--repository', work / 'source', '--base', base,
            '--mappings', policy, '--selection-scopes', scope, '--output', out)
        report = json.loads(out.read_text())['preview']['after']
        row = compact(report)
        assert row == compact(report['selectionScopes'][0]['report'])
        if case in ('staleID', 'omittedCaller', 'staleReset'):
            assert row['helpers'][0]['status'] == 'unproven' and other in row['selected'], case
        elif case in ('inputPin', 'module', 'factory'):
            assert registered in row['reasons'][discovery], case
        else:
            assert independent in row['reasons'][unresolved], case
        ledger['controls'][case] = row
        print('Retained fallback for', case, flush=True)
    return ledger


if __name__ == '__main__':
    main()
