#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Exercise package-macro trust, head-only capture and retained verification.

Uses the same CasePaths revision as the #107 consumer. No global trust settings
or package approvals are changed. --require-untrusted requires the default-policy
capture to fail with Xcode's package macro approval diagnostic.
"""
import argparse
from saved_graph import read_graph
import hashlib
import json
import os
import platform
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--tool', type=Path, required=True)
parser.add_argument('--destination', required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--require-untrusted', action='store_true')
parser.add_argument('--keep-work', action='store_true')
args = parser.parse_args()
tool = args.tool.resolve(strict=True)
directory = Path(tempfile.mkdtemp(prefix='impact-macro-policy-')).resolve()
source = directory / 'source'
print(directory, flush=True)
succeeded = False


def run(command, *, env=None, success=True, name=None):
    result = subprocess.run(list(map(str, command)), cwd=source, env=env, text=True, capture_output=True)
    if name:
        (directory / (name + '.log')).write_text(result.stdout + result.stderr)
    if success:
        assert result.returncode == 0, (command, result.stdout[-2000:], result.stderr[-8000:])
    return result


def git(*command):
    return run(['git', *command]).stdout.strip()


def commit(message):
    git('add', '.')
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', message)
    return git('rev-parse', 'HEAD')


def passthrough(values):
    return ['--', *values]


try:
    shutil.copytree(ROOT / 'Fixtures/XcodeUITests', source)
    (source / '.gitignore').write_text('.build/\nxcuserdata/\n')
    project = source / 'ImpactDemo.xcodeproj/project.pbxproj'
    value = plistlib.loads(project.read_bytes())
    objects = value['objects']
    package, product, build_file = ('10700000000000000000000' + str(i) for i in range(3))
    objects[package] = dict(isa='XCRemoteSwiftPackageReference',
                           repositoryURL='https://github.com/pointfreeco/swift-case-paths',
                           requirement=dict(kind='exactVersion', version='1.10.0'))
    objects[product] = dict(isa='XCSwiftPackageProductDependency', package=package, productName='CasePaths')
    objects[build_file] = dict(isa='PBXBuildFile', productRef=product)
    objects[value['rootObject']]['packageReferences'] = [package]
    unit_target = next(v for v in objects.values() if v.get('isa') == 'PBXNativeTarget' and v['name'] == 'UnitTests')
    unit_target['packageProductDependencies'] = [product]
    frameworks = next(objects[key] for key in unit_target['buildPhases'] if objects[key]['isa'] == 'PBXFrameworksBuildPhase')
    frameworks['files'].append(build_file)
    project.write_bytes(plistlib.dumps(value, sort_keys=False))
    unit = source / 'UnitTests/ProductionTests.swift'
    unit.write_text('import CasePaths\n@CasePathable private enum MacroFixture { case value(Int) }\n' + unit.read_text())
    common = ['--project', source / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo',
              '--test-plan', 'AllTests', '--configuration', 'Debug', '--destination', args.destination]
    run(['xcodebuild', '-resolvePackageDependencies', '-project', source / 'ImpactDemo.xcodeproj',
         '-scheme', 'ImpactDemo'], name='resolve')
    resolution = json.loads(next(source.rglob('Package.resolved')).read_text())
    pins = {pin['identity']: pin['state']['revision'] for pin in resolution['pins']}
    # This fixture's reviewed macro expands syntax only. Pin its implementation
    # and SwiftSyntax dependency explicitly; successful compilation is not the
    # input access contract.
    (source / '.swift-test-selection-macro-inputs.json').write_text(json.dumps(dict(version=1,
        plugins=[dict(module='CasePathsMacros', package='swift-case-paths', access='syntax-and-declared-files')],
        packages={name: pins[name] for name in ['swift-case-paths', 'swift-syntax']},
        files=[], externalFiles={}), indent=2) + '\n')
    git('init', '-q')
    base = commit('Package-macro baseline')
    unit.write_text(unit.read_text().replace('XCTAssertEqual(sharingTitle(), "Sharing")',
                                            'XCTAssertEqual(sharingTitle(), "Sharing", "edited test")'))
    head = commit('Edit one macro-package consumer test')
    wrapper = directory / 'bin'
    wrapper.mkdir()
    calls = directory / 'calls.jsonl'
    real_xcode = subprocess.check_output(['xcrun', '--find', 'xcodebuild'], text=True).strip()
    (wrapper / 'xcodebuild').write_text(
        "#!/usr/bin/env python3\nimport json,os,sys\n"
        "with open(os.environ['IMPACT_CALLS'],'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')\n"
        "os.execv(os.environ['IMPACT_XCODE'],[os.environ['IMPACT_XCODE'],*sys.argv[1:]])\n")
    (wrapper / 'xcodebuild').chmod(0o755)
    env = dict(os.environ, PATH=str(wrapper) + os.pathsep + os.environ['PATH'],
               IMPACT_CALLS=str(calls), IMPACT_XCODE=real_xcode)
    # Host macro dependencies otherwise build both macOS architectures. Capture
    # supports one compiler invocation per module; keep that existing constraint.
    ordinary = ['-jobs', '3', 'ONLY_ACTIVE_ARCH=YES', 'ARCHS=' + platform.machine(), 'ISSUE107_LITERAL=value with spaces']
    additional = ['-skipMacroValidation', *ordinary]

    def select(name, extra, success=True):
        bundle, report = directory / name, directory / (name + '.json')
        calls.write_text('')
        result = run([tool, 'select', *common, '--base', base, '--head', head, '--merge-base', '--head-only',
                      '--build-time-sil', ROOT / 'Scripts/capture-build.py', '--retain-build', bundle,
                      '--format', 'json', '--output', report, *passthrough(extra)],
                     env=env, success=success, name=name)
        return result, bundle, report

    default, default_bundle, _ = select('default-policy', ordinary, success=False)
    default_logs = default.stderr + '\n'.join(path.read_text() for path in default_bundle.rglob('*.log'))
    untrusted = default.returncode != 0 and 'must be enabled before it can be used' in default_logs and 'CasePathsMacros' in default_logs
    if args.require_untrusted:
        assert untrusted, 'Run this control on an account without approval for CasePaths 1.10.0; see default-policy.log'
    print('PASS default policy retains package trust validation' if untrusted else
          'NOTE package already approved; untrusted-account control was not established', flush=True)

    _, bundle, report_path = select('explicit-policy', additional)
    report = json.loads(report_path.read_text())
    graph = read_graph(tool, bundle / 'head-graph.json')
    assert json.loads(graph['buildArtifact']['context']['xcodebuildArguments']) == additional
    seal = json.loads((bundle / 'SILCapture/build.json').read_text())
    assert seal['inputIdentity']['xcodebuildArguments'] == additional
    assert seal['macroInputs']['modules'] == {'CasePathsMacros': 'swift-case-paths'}
    assert graph['buildArtifact'].get('helperBindingBuild'), graph['buildArtifact'].get('helperBindingBuildFailure')
    assert not any('Fresh compiler input inventory unavailable' in d.get('fallback', {}).get('firstBoundary', '') for d in report['diagnostics'])
    invocations = list(map(json.loads, calls.read_text().splitlines()))
    builds = [v for v in invocations if 'build-for-testing' in v and '-showBuildSettings' not in v]
    assert len(builds) == 1 and Path(builds[0][builds[0].index('-derivedDataPath') + 1]).resolve().parent == bundle
    phases = [v for v in invocations if 'build-for-testing' in v or '-enumerate-tests' in v]
    assert phases and all('-skipMacroValidation' in v and 'ISSUE107_LITERAL=value with spaces' in v for v in phases)
    assert any('-enumerate-tests' in v for v in phases), invocations
    assert report['analysisMode'] == 'head-only-git-syntax' and report['headRevision'] == head
    assert 'UnitTests/ProductionTests/testSharing()' in report['selectedTests']
    assert any(v['phase'] == 'captureConsumption' for v in report['analysisEvents'])
    assert not any(v['phase'] == 'compilerReplay' for v in report['analysisEvents'])
    print('PASS macro-package capture and selection use exactly one head build without replay', flush=True)

    calls.write_text('')
    verify = [tool, 'verify-build', *common, '--report', report_path, '--head-graph', bundle / 'head-graph.json']
    for extra in [[], ordinary, list(reversed(additional))]:
        rejected = run([*verify, *passthrough(extra)], env=env, success=False)
        assert rejected.returncode != 0 and 'context does not match' in rejected.stderr
    verified = json.loads(run([*verify, *passthrough(additional)], env=env).stdout)
    assert Path(verified['xctestrun']).exists()
    replay = json.loads(run([tool, 'select', *common, '--base', base, '--head', head, '--head-only',
                            '--head-graph', bundle / 'head-graph.json', '--format', 'json', *passthrough(additional)], env=env).stdout)
    assert replay['selectedTests'] == report['selectedTests']
    run([tool, 'mapping-review', '--graph', bundle / 'head-graph.json', '--repository', source,
         '--base', base, '--mappings', source / '.swift-test-selection.json'], env=env)
    verification_calls = list(map(json.loads, calls.read_text().splitlines()))
    assert not any('build-for-testing' in v or 'test-without-building' in v for v in verification_calls)
    print('PASS retained verification, saved selection and mapping review preserve argument identity', flush=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(dict(workspace=str(directory), analyzerSHA256=hashlib.sha256(tool.read_bytes()).hexdigest(),
        destination=args.destination, base=base, head=head, untrustedDefaultRejected=untrusted,
        additionalArguments=additional, headBuildCount=len(builds), compilerReplay=False,
        selectedTests=report['selectedTests'], buildArtifactID=graph['buildArtifact']['id'],
        phases=report['analysisEvents'], verifiedXctestrun=verified['xctestrun']), indent=2) + '\n')
    succeeded = True
finally:
    if succeeded and not args.keep_work:
        shutil.rmtree(directory)
    else:
        print('Retained evidence:', directory, flush=True)
