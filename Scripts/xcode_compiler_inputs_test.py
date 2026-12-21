#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Matched availability controls: fresh capture, saved review and product verification."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
from xcode_reviewed_effects_test import prepare, ROOT, UI


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--xcodebuild-arg', action='append', default=[])
    parser.add_argument('--cache-setting', action='append', choices=['NO', 'YES'])
    args = parser.parse_args()
    tool = args.tool.resolve(strict=True)
    work = (args.work or Path(tempfile.mkdtemp(prefix='compiler-input-controls-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    ledger = {}
    cases = [(cache, name, version, loader) for cache in (args.cache_setting or ['NO', 'YES'])
             for name, version, loader in [('control', 16, False), ('availability', 27, False), ('xctcontext', 27, False), ('mixed', 27, True)]]
    for cache, variant, version, loader in cases:
        name = cache.lower() + '-' + variant
        folder = work / name
        folder.mkdir(exist_ok=True)
        app, retained = folder / 'source', folder / 'retained'
        graph = retained / 'head-graph.json'
        def run(*command): return subprocess.check_output(list(map(str, command)), cwd=app, text=True).strip()
        if not app.exists():
            prepare(app)
            registration = app / 'UnitTests/Registration.swift'
            text = registration.read_text().replace('#expect(true)', f'if #available(iOS {version}.0, *) {{ #expect(seed() == 4) }} else {{ #expect(seed() > 0) }}')
            if variant == 'xctcontext': text += '\nimport XCTest\npublic func activityType() -> Any.Type { XCTContext.self }\n'
            if loader: text += '\nimport Darwin\npublic func projectLookup() { _ = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "projectHook") }\n'
            registration.write_text(text)
            run('git', 'init', '-q')
            mappings = app / '.swift-test-selection.json'
            policy = json.loads(mappings.read_text())
            policy['swiftTestingDiscoveryRules'][0]['inputs']['UnitTests/Registration.swift'] = run('git', 'hash-object', 'UnitTests/Registration.swift')
            mappings.write_text(json.dumps(policy))
            ui = app / UI
            ui.write_text(ui.read_text().replace('"after"', '"before"'))
            run('git', 'add', '.')
            run('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Base')
            ui.write_text(ui.read_text().replace('"before"', '"after"'))
            run('git', 'add', '.')
            run('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Assertion message')
        options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests', '--configuration', 'Debug',
                   '--destination', args.destination, '--strict-mappings', '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
        options += ['--xcodebuild-arg=' + value for value in ['ONLY_ACTIVE_ARCH=YES', 'ARCHS=arm64',
                    'COMPILER_INDEX_STORE_ENABLE=NO', 'COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES',
                    'COMPILATION_CACHE_ENABLE_CACHING=' + cache] + args.xcodebuild_arg]
        report = folder / 'capture.json'
        if not graph.exists():
            run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--build-time-sil', ROOT / 'Scripts/capture-build.py',
                '--retain-build', retained, '--format', 'json', '--output', report)
        fresh = json.loads(report.read_text())
        saved = json.loads(run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--head-graph', graph, '--format', 'json'))
        assert saved['selectedTests'] == fresh['selectedTests'], (name, saved, fresh)
        verify = [tool, 'verify-build', *options, '--report', report, '--head-graph', graph]
        verified = json.loads(run(*verify))
        assert verified['selectedTests'] == fresh['selectedTests']
        if name == 'yes-control':
            # The final execution check must authenticate the CAS even though
            # verify-build does not reconstruct the selection-time inventory.
            store = retained / 'DerivedData/CompilationCache.noindex/builtin'
            withheld = store.with_name('withheld-builtin')
            assert store.is_dir() and not withheld.exists()
            store.rename(withheld)
            try:
                rejected = subprocess.run(verify, cwd=app, text=True, capture_output=True)
                assert rejected.returncode and 'Missing or redirected compiler CAS' in rejected.stderr, rejected
            finally:
                withheld.rename(store)
            assert json.loads(run(*verify)) == verified
        audit = json.loads(run(tool, 'runtime-audit', '--graph', graph))
        (folder / 'audit.json').write_text(json.dumps(audit, indent=2))
        (folder / 'verified.json').write_text(json.dumps(verified, indent=2))
        assert audit['clangInputs']['verified'], audit['clangInputs']
        process = audit['processes']['UnitTests']
        if loader:
            assert 'dynamic loading' in process.get('failure', ''), process
            assert 'UnitTests/Recovery/first()' in fresh['selectedTests']
        else:
            assert len(fresh['selectedTests']) == 6, fresh['selectedTests']
            assert not process.get('failure'), process
            assert 'UnitTests/Recovery/first()' not in fresh['selectedTests']
        seal = json.loads((retained / 'SILCapture/build.json').read_text())
        drivers = seal['drivers']
        cached_drivers = sum('-cache-compile-job' in invocation for invocation in drivers.values())
        assert cached_drivers == (len(drivers) if cache == 'YES' else 0), drivers
        assert any('UnitTests.xctest/UnitTests' in image and not proof.get('failure')
                   for image, proof in seal['linkedInputs'].items()), seal['linkedInputs']
        ledger[name] = dict(selectedTests=fresh['selectedTests'], totalTests=fresh['totalTests'], process=process,
                            clangInputs=audit['clangInputs'], cachedDrivers=cached_drivers, driverCount=len(drivers),
                            savedReviewAgrees=True, productsVerified=True)
        (work / 'results.json').write_text(json.dumps(ledger, indent=2))
        print(name, len(fresh['selectedTests']), process.get('failure', 'verified'), flush=True)
    verified_controls = [row['selectedTests'] for key, row in ledger.items() if not key.endswith('-mixed')]
    assert all(ids == verified_controls[0] for ids in verified_controls)
    print('Matched controls converged; real lookup retained fallback:', work, flush=True)


if __name__ == '__main__': main()
