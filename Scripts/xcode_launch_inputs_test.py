#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Check per-launch feature paths using one fresh captured Xcode head.

This checks feature-edge precision independently of unresolved runtime fallbacks.
Optional execution verifies retained products and checks the exact native leaves;
neither mode asserts an exact complete dependency selection.
"""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'Fixtures/LaunchEnvironment'
PREFIX = 'CheckoutUITests/Journeys/'


def prepare(app, package_resources=False):
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', app)
    source = app / 'App/App.swift'
    app_source = source.read_text().replace('"Hello, checkout"', 'fixtureText()')
    app_source = app_source.replace('controller.view.addSubview(label)', '''controller.view.addSubview(label)
        let presence = UILabel(frame: CGRect(x: 30, y: 180, width: 300, height: 50))
        presence.text = Configuration.mode == nil ? "absent" : "present"
        presence.accessibilityIdentifier = "mode-presence"
        controller.view.addSubview(presence)''')
    app_source = app_source.replace('window.contentView!.addSubview(label)', '''window.contentView!.addSubview(label)
        let presence = NSTextField(labelWithString: Configuration.mode == nil ? "absent" : "present")
        presence.setAccessibilityIdentifier("mode-presence")
        presence.frame = NSRect(x: 30, y: 40, width: 300, height: 30)
        window.contentView!.addSubview(presence)''')
    source.write_text(app_source)
    for name, path in [('Launch.swift', 'App/Common.swift'), ('Settings.swift', 'App/Sharing.swift'),
                       ('Journeys.swift', 'CheckoutUITests/CheckoutUITests.swift')]:
        shutil.copyfile(FIXTURE / name, app / path)
    (app / 'App/Notes.swift').write_text('func notesTitle() -> String { "Notes" }\n')
    (app / 'UnitTests/ProductionTests.swift').write_text('''import Testing
@Test func independent() { #expect(1 + 1 == 2) }
''')
    # Real applications compile actool's generated resource symbols alongside
    # the reviewed launch input. A hand-written source-only fixture missed that
    # ownership boundary even though its feature-edge assertions passed.
    assets = app / 'App/Assets.xcassets'
    color = assets / 'AccentColor.colorset'
    color.mkdir(parents=True)
    info = dict(author='xcode', version=1)
    (assets / 'Contents.json').write_text(json.dumps(dict(info=info)) + '\n')
    (color / 'Contents.json').write_text(json.dumps(dict(info=info, colors=[
        dict(idiom='universal', color={'color-space': 'srgb', 'components':
             dict(red='0.2', green='0.4', blue='0.6', alpha='1.0')})])) + '\n')
    project = app / 'ImpactDemo.xcodeproj/project.pbxproj'
    data = plistlib.loads(project.read_bytes())
    objects = data['objects']
    reference, build = 'F00000000000000000000001', 'F00000000000000000000002'
    assert reference not in objects and build not in objects
    objects[reference] = dict(isa='PBXFileReference', lastKnownFileType='folder.assetcatalog',
                              path='App/Assets.xcassets', sourceTree='<group>')
    objects[build] = dict(isa='PBXBuildFile', fileRef=reference)
    objects['000000000000000000000001']['children'].append(reference)
    objects['00000000000000000000000C']['files'].append(build)
    settings = objects['000000000000000000000007']['buildSettings']
    settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
    settings['MACOSX_DEPLOYMENT_TARGET'] = '14.0'
    settings['ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS'] = 'NO'
    if package_resources:
        package = app / 'ResourceSupport'
        sources = package / 'Sources/ResourceSupport'
        resources = sources / 'Resources'
        resources.mkdir(parents=True)
        (resources / 'value.txt').write_text('native resource fixture\n')
        (package / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ResourceSupport", platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ResourceSupport", targets: ["ResourceSupport"])],
    targets: [.target(name: "ResourceSupport", resources: [.process("Resources")])])
''')
        (sources / 'ResourceSupport.swift').write_text('''import Foundation
public func resourceBundleName() -> String { Bundle.module.bundleURL.lastPathComponent }
''')
        # Execute the generated accessor in the native app as well as sealing
        # its producer. The fixture's visible labels and dependency oracle stay
        # unchanged; merely declaring an unused package would miss this path.
        app_source = 'import ResourceSupport\n' + source.read_text()
        app_source = app_source.replace('        let label = ',
            '        precondition(resourceBundleName() == "ResourceSupport_ResourceSupport.bundle")\n        let label = ')
        source.write_text(app_source)
        reference, product, build = ['F0000000000000000000000' + str(i) for i in [3, 4, 5]]
        assert not {reference, product, build}.intersection(objects)
        objects[reference] = dict(isa='XCLocalSwiftPackageReference', relativePath='ResourceSupport')
        objects[product] = dict(isa='XCSwiftPackageProductDependency', package=reference, productName='ResourceSupport')
        objects[build] = dict(isa='PBXBuildFile', productRef=product)
        objects['000000000000000000000020']['packageReferences'] = [reference]
        objects['00000000000000000000000D']['packageProductDependencies'] = [product]
        objects['00000000000000000000000B']['files'].append(build)
    project.write_bytes(plistlib.dumps(data, sort_keys=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--execute', action='store_true',
                        help='Verify retained products, run them without rebuilding and check every native leaf.')
    parser.add_argument('--package-resources', action='store_true',
                        help='Include and execute a native Xcode-generated Swift package resource accessor.')
    args = parser.parse_args()
    tool = args.tool.resolve(strict=True)
    executable_digest = hashlib.sha256(tool.read_bytes()).hexdigest()
    helper = ROOT / 'Scripts/capture-build.py'
    helper_files = [helper] + [ROOT / 'Scripts/Experimental' / name for name in
                             ['prepare_sil_capture.py', 'capture_swiftc.py', 'capture_inputs.py', 'macro_launcher.py']]

    def helper_identity():
        files = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in helper_files}
        return hashlib.sha256(json.dumps(files, sort_keys=True, separators=(',', ':')).encode()).hexdigest()

    helper_digest = helper_identity()
    work = (args.work or Path(tempfile.mkdtemp(prefix='launch-inputs-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    app, bundle = work / 'source', work / 'retained'
    graph = bundle / 'head-graph.json'
    print('Retained products and reports in', work, flush=True)

    def run(*command):
        if command[0] == tool:
            assert hashlib.sha256(tool.read_bytes()).hexdigest() == executable_digest, 'Analyzer executable changed during validation'
            assert helper_identity() == helper_digest, 'Capture helper changed during validation'
        return subprocess.check_output(command, cwd=app, text=True).strip()

    options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo',
               '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', args.destination,
               '--strict-mappings', '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    if not graph.exists():
        prepare(app, package_resources=args.package_resources)
        run('git', 'init', '-q')
        mapping = dict(version=3, runtimeDependencyPolicy='declared',
                       sourceLocationPolicy='diagnosticLineColumn', features=[
                           dict(name='launch', symbols=['**fixtureText**'], tests=[PREFIX.rstrip('/')]),
                           dict(name='settings', sources=['App/Sharing.swift'],
                                tests=[PREFIX + 'settings()', PREFIX + 'relaunch()',
                                       PREFIX + 'removeAfterRelaunch()'])],
                       launchEnvironmentRules=[dict(target='CheckoutUITests', applicationTarget='ImpactDemo',
                           source='App/Common.swift', sourceBlob=run('git', 'hash-object', 'App/Common.swift'),
                           declaration='Configuration.mode', key='MODE',
                           rationale='Literal overrides and explicit removals are compiler-bound; unmodified keys stay unknown.')])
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
            '--build-time-sil', helper, '--retain-build', bundle,
            '--format', 'json', '--output', work / 'capture.json')
    capture = json.loads((work / 'capture.json').read_text())
    complete = json.loads((bundle / 'complete.json').read_text())
    assert complete['inputIdentity']['analyzerExecutable'] == executable_digest, 'Captured head belongs to a different analyzer executable'
    assert complete['inputIdentity']['buildTimeSIL'] == helper_digest, 'Captured head belongs to a different capture helper'
    assert helper_identity() == helper_digest, 'Capture helper changed during validation'
    # Also validate a reused capture in analysis-only mode. A successful audit
    # command alone does not authenticate its products or executable identity.
    verified = json.loads(run(tool, 'verify-build', *options,
                              '--report', work / 'capture.json', '--head-graph', graph))
    (work / 'verified.json').write_text(json.dumps(verified, indent=2) + '\n')
    expected = sorted(capture['selectedTests'])
    assert verified['shouldRun'] and sorted(verified['selectedTests']) == expected, verified
    assert verified['buildArtifactID'] == capture['buildArtifactID'], verified
    assert verified['headRevision'] == run('git', 'rev-parse', 'HEAD'), verified
    assert sorted(verified['onlyTestingArguments']) == ['-only-testing:' + t for t in expected], verified
    # The graph uses the tool's compact archive even with a .json suffix. Read
    # its validated public audit instead of assuming a JSON storage encoding.
    audit_path = work / 'runtime-audit.json'
    run(tool, 'runtime-audit', '--graph', graph, '--output', audit_path)
    audit = json.loads(audit_path.read_text())
    generated = audit.get('generatedSourceBoundaries', {}).get('ImpactDemo', [])
    assert len(generated) == 1, generated
    assert generated[0]['logicalPath'].endswith('/GeneratedAssetSymbols.swift'), generated
    assert generated[0]['generatorInputs']['generator'].startswith('xcode-actool-symbols-v1\n'), generated
    if args.package_resources:
        package = audit.get('generatedSourceBoundaries', {}).get('ResourceSupport', [])
        assert len(package) == 1, package
        assert package[0]['logicalPath'].endswith('/DerivedSources/resource_bundle_accessor.swift'), package
        assert package[0]['generatorInputs']['generator'] == 'xcode-auxiliary-file-v1', package
    decisions = capture.get('launchEnvironmentDecisions', [])
    assert len(decisions) == 1 and decisions[0]['status'] == 'validated', decisions
    decision = decisions[0]
    assert decision['valuesByTest'] == {PREFIX + 'settings()': ['settings'],
                                      PREFIX + 'notes()': ['notes'],
                                      PREFIX + 'relaunch()': ['notes', 'settings'],
                                      PREFIX + 'removeAfterRelaunch()': ['settings'],
                                      PREFIX + 'removed()': []}, decision
    assert decision['absentValueTests'] == [PREFIX + 'removeAfterRelaunch()', PREFIX + 'removed()'], decision
    assert list(decision['unprovenTests']) == [PREFIX + 'unknown()'], decision
    feature = sorted(e['test'] for e in capture['explanations']
                     if e['kind'] == 'explicitMapping' and e['path'][0] == 'launch')
    assert feature == [PREFIX + 'relaunch()', PREFIX + 'removeAfterRelaunch()',
                       PREFIX + 'settings()', PREFIX + 'unknown()'], feature
    # Independent resource/startup/registration/callback uncertainty cannot be
    # cleared by a launch value. Its target can be the hosted unit process;
    # supported UI-runner startup need not keep an unrelated notes journey.
    fallback = sorted({t for d in capture['diagnostics'] for t in d['tests']})
    assert 'UnitTests/independent()' in fallback, fallback
    assert set(capture['selectedTests']) == set(feature).union(fallback), capture['selectedTests']
    for test in [PREFIX + 'notes()', PREFIX + 'removed()']:
        if test not in capture['selectedTests']:
            process = audit['processes']['CheckoutUITests']
            assert not process.get('failure') and not process.get('linkedFailure'), process
            assert not audit['testDiagnostics'].get(test), audit['testDiagnostics'].get(test)
            assert not audit['graphDiagnostics'], audit['graphDiagnostics']
    builds = [e for e in capture['analysisEvents'] if e['phase'] == 'build']
    assert len(builds) == 1 and builds[0]['revision'] == run('git', 'rev-parse', 'HEAD')
    assert not any(e['phase'] == 'compilerReplay' for e in capture['analysisEvents'])
    ledger = dict(head=run('git', 'rev-parse', 'HEAD'), base=(work / 'base').read_text(),
                  artifact=capture['buildArtifactID'], headBuilds=1, baseBuilds=0, compilerReplays=0,
                  analyzerExecutable=executable_digest, captureHelper=helper_digest,
                  graphDigest=complete['graphDigest'], retainedProductsVerified=True,
                  launchDecision=decision, featureCandidates=feature, independentFallbacks=fallback,
                  selected=capture['selectedTests'], exactSelectionProven=False)
    if args.package_resources:
        ledger['nativePackageResourceAccessor'] = dict(module='ResourceSupport',
            logicalPath=package[0]['logicalPath'], contentDigest=package[0]['contentDigest'],
            generatorIdentity=package[0]['generatorIdentity'])
    if args.execute:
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
