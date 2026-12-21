#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Capture an iOS hostless test using transitive package frameworks and a pinned host macro."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run(*args, cwd):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, text=True).strip()


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def prepare(work, clang_inputs=False):
    app = work / 'source'
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', app)
    macro = work / 'fixture-macros'
    write(macro / 'Package.swift', '''// swift-tools-version: 6.0
import PackageDescription
import CompilerPluginSupport
let package = Package(name: "FixtureMacros", platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "MacroSupport", targets: ["MacroSupport"])],
    dependencies: [.package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "600.0.1")],
    targets: [.macro(name: "AnswerPlugin", dependencies: [
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax")]),
        .target(name: "MacroSupport", dependencies: ["AnswerPlugin"])])
''')
    write(macro / 'Sources/MacroSupport/Answer.swift', '''@freestanding(expression) public macro answer() -> Int = #externalMacro(module: "AnswerPlugin", type: "Answer")
''')
    write(macro / 'Sources/AnswerPlugin/Answer.swift', '''import SwiftCompilerPlugin
import SwiftSyntax
import SwiftSyntaxMacros
public struct Answer: ExpressionMacro {
    public static func expansion(of node: some FreestandingMacroExpansionSyntax, in context: some MacroExpansionContext) throws -> ExprSyntax { "42" }
}
@main struct Plugin: CompilerPlugin { let providingMacros: [Macro.Type] = [Answer.self] }
''')
    if clang_inputs:
        manifest = macro / 'Package.swift'
        manifest.write_text(manifest.read_text().replace('.target(name: "MacroSupport", dependencies: ["AnswerPlugin"])',
            '.target(name: "NativeShim"), .target(name: "MacroSupport", dependencies: ["AnswerPlugin", "NativeShim"])'))
        write(macro / 'Sources/NativeShim/include/Value.h', 'static inline int nativeValue(void) { return 0; }\n')
        write(macro / 'Sources/NativeShim/Value.c', '#include "Value.h"\n')
        support = macro / 'Sources/MacroSupport/Answer.swift'
        support.write_text('import NativeShim\n' + support.read_text())
    run('git', 'init', '-q', cwd=macro)
    run('git', 'add', '.', cwd=macro)
    run('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Pinned macro', cwd=macro)
    revision = run('git', 'rev-parse', 'HEAD', cwd=macro)
    write(app / 'Packages/Leaf/Package.swift', f'''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Leaf", platforms: [.iOS(.v16)], products: [.library(name: "Leaf", type: .dynamic, targets: ["Leaf"])],
    dependencies: [.package(url: "{macro.as_uri()}", revision: "{revision}")],
    targets: [.target(name: "Leaf", dependencies: [.product(name: "MacroSupport", package: "fixture-macros")])])
''')
    write(app / 'Packages/Leaf/Sources/Leaf/Leaf.swift', 'import MacroSupport\npublic func leaf() -> Int { #answer() }\n')
    write(app / 'Packages/Middle/Package.swift', '''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Middle", platforms: [.iOS(.v16)], products: [.library(name: "Middle", type: .dynamic, targets: ["Middle"])],
    dependencies: [.package(path: "../Leaf")], targets: [.target(name: "Middle", dependencies: [.product(name: "Leaf", package: "Leaf")])])
''')
    write(app / 'Packages/Middle/Sources/Middle/Middle.swift', 'import Leaf\npublic func middle() -> Int { leaf() }\n')
    write(app / 'UnitTests/ProductionTests.swift', 'import Testing\nimport Middle\n@Test func packageValue() { #expect(middle() == 42) }\n')
    project = app / 'ImpactDemo.xcodeproj/project.pbxproj'
    model = plistlib.loads(project.read_bytes())
    objects = model['objects']
    unit = next(o for o in objects.values() if o.get('isa') == 'PBXNativeTarget' and o.get('name') == 'UnitTests')
    for obj in objects.values():
        settings = obj.get('buildSettings', {})
        if settings.get('PRODUCT_BUNDLE_IDENTIFIER') == 'org.example.SwiftTestSelection.UnitTests':
            for key in list(settings):
                if key.startswith('TEST_HOST') or key == 'BUNDLE_LOADER': settings[key] = ''
    package, product, build = [f'142{i:021}' for i in range(3)]
    objects[package] = dict(isa='XCLocalSwiftPackageReference', relativePath='Packages/Middle')
    objects[product] = dict(isa='XCSwiftPackageProductDependency', package=package, productName='Middle')
    objects[build] = dict(isa='PBXBuildFile', productRef=product)
    objects[model['rootObject']].setdefault('packageReferences', []).append(package)
    unit.setdefault('packageProductDependencies', []).append(product)
    phase = next(objects[k] for k in unit['buildPhases'] if objects[k]['isa'] == 'PBXFrameworksBuildPhase')
    phase['files'].append(build)
    project.write_bytes(plistlib.dumps(model))
    plan = app / 'AllTests.xctestplan'
    data = json.loads(plan.read_text())
    data['testTargets'] = [t for t in data['testTargets'] if t['target']['name'] == 'UnitTests']
    plan.write_text(json.dumps(data))
    run('xcodebuild', '-resolvePackageDependencies', '-project', app / 'ImpactDemo.xcodeproj', '-scheme', 'ImpactDemo', cwd=app)
    if clang_inputs:
        resolution = json.loads(next(app.rglob('Package.resolved')).read_text())
        pins = {p['identity']: p['state']['revision'] for p in resolution['pins']}
        write(app / '.swift-test-selection-macro-inputs.json', json.dumps(dict(version=1,
            plugins=[dict(module='AnswerPlugin', package='fixture-macros', access='syntax-and-declared-files')],
            packages={name: pins[name] for name in ['fixture-macros', 'swift-syntax']}, files=[], externalFiles={})))
    run('git', 'init', '-q', cwd=app)
    run('git', 'add', '.', cwd=app)
    unit_source = app / 'UnitTests/ProductionTests.swift'
    unit_source.write_text(unit_source.read_text().replace('== 42', '== 43'))
    run('git', 'add', '.', cwd=app)
    run('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Base assertion', cwd=app)
    unit_source.write_text(unit_source.read_text().replace('== 43', '== 42'))
    run('git', 'add', '.', cwd=app)
    run('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Head assertion', cwd=app)
    return app, revision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--validate-existing', action='store_true', help='Revalidate an unchanged retained capture in --work')
    args = parser.parse_args()
    work = (args.work or Path(tempfile.mkdtemp(prefix='sti-package-inventory-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    tool = args.tool.resolve()
    if args.validate_existing:
        if not args.work:
            parser.error('--validate-existing requires --work')
        app = work / 'source'
        revision = run('git', 'rev-parse', 'HEAD', cwd=work / 'fixture-macros')
    else:
        app, revision = prepare(work)
    options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests', '--configuration', 'Debug',
               '--destination', args.destination, '--xcodebuild-arg=-skipMacroValidation', '--xcodebuild-arg=COMPILATION_CACHE_ENABLE_CACHING=NO',
               '--xcodebuild-arg=ONLY_ACTIVE_ARCH=YES', '--xcodebuild-arg=ARCHS=arm64', '--xcodebuild-arg=-jobs', '--xcodebuild-arg=3',
               '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    retained = work / 'retained'
    report = work / 'capture.json'
    if not args.validate_existing:
        run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--build-time-sil', ROOT / 'Scripts/capture-build.py',
            '--retain-build', retained, '--format', 'json', '--output', report, cwd=app)
    validate(tool, options, work, app, revision, args.output, args.destination)


def validate(tool, options, work, app, revision, output_path, destination):
    retained = work / 'retained'
    report = work / 'capture.json'
    capture = json.loads(report.read_text())
    selected = capture.get('selectedTests')
    assert selected == ['UnitTests/packageValue()'], f'Unexpected fixture selection: {selected}'
    audit = json.loads(run(tool, 'runtime-audit', '--graph', retained / 'head-graph.json', cwd=app))
    (work / 'audit.json').write_text(json.dumps(audit, indent=2))
    process = audit['processes']['UnitTests']
    assert not process.get('failure'), process
    # runtime-audit decoded and validated the archive. Read its metadata here
    # only to assert the resource result; this does not manufacture evidence.
    archive = (retained / 'head-graph.json').read_bytes()
    metadata = json.loads(plistlib.loads(archive[len(b'STIGRAPH1\n') + 64:])['metadata'])
    resources = metadata['buildArtifact']['headOnlyBuildEvidence']
    assert resources['resourceInputs'] is not None, resources
    assert resources['resourceCoverage'] == 'complete', resources
    assert not resources.get('resourceFailure'), resources
    saved = json.loads(run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--head-graph', retained / 'head-graph.json', '--format', 'json', cwd=app))
    assert saved['selectedTests'] == capture['selectedTests']
    assert saved['diagnostics'] == capture['diagnostics']
    verified = json.loads(run(tool, 'verify-build', *options, '--report', report, '--head-graph', retained / 'head-graph.json', cwd=app))
    assert verified['selectedTests'] == capture['selectedTests']
    binary = next((retained / 'DerivedData/Build/Products/Debug-iphonesimulator/PackageFrameworks').glob('Middle*.framework/Middle*'))
    original = binary.read_bytes()
    try:
        binary.write_bytes(original + b'changed product')
        rejected = subprocess.run([str(tool), 'verify-build', *map(str, options), '--report', str(report), '--head-graph', str(retained / 'head-graph.json')], cwd=app, capture_output=True, text=True)
        assert rejected.returncode != 0, rejected.stdout
    finally:
        binary.write_bytes(original)
    # Execute the selected entry and ensure a
    # successful process actually ran the Swift Testing entry.
    result = Path(tempfile.mkdtemp(prefix='execution-', dir=work)) / 'tests.xcresult'
    xctestrun = next((retained / 'DerivedData/Build/Products').glob('*.xctestrun'))
    output = run('xcodebuild', 'test-without-building', '-xctestrun', xctestrun, '-destination', destination,
                 *(f'-only-testing:{test}' for test in selected), '-resultBundlePath', result, cwd=app)
    (work / 'execution.log').write_text(output)
    summary = json.loads(run('xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', result, '--format', 'json', cwd=app))
    assert summary['passedTests'] == len(selected) and summary['failedTests'] == 0, summary
    output_path.write_text(json.dumps(dict(macroRevision=revision, process=process, savedReplayAgrees=True,
        productsVerified=True, changedProductRejected=True, resourceCoverage=resources['resourceCoverage'], selectedTests=selected, passedTests=summary['passedTests'], retained=str(retained)), indent=2))


if __name__ == '__main__':
    main()
