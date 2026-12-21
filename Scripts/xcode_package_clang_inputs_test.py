#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Pinned macro plus tracked and generated package maps, fresh and retained."""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import stat
import subprocess
import tempfile
from xcode_package_inventory_test import prepare, run, ROOT


@contextmanager
def writable(path):
    mode = stat.S_IMODE(path.stat().st_mode)
    try:
        path.chmod(mode | stat.S_IWUSR)
        yield
    finally: path.chmod(mode)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--cache-setting', choices=['NO', 'YES'], default='NO')
    args = parser.parse_args()
    work = (args.work or Path(tempfile.mkdtemp(prefix='package-clang-controls-'))).resolve()
    work.mkdir(parents=True, exist_ok=True)
    tool = args.tool.resolve(strict=True)
    app = work / 'source'
    if not app.exists(): app, _ = prepare(work, clang_inputs=True)
    options = ['--project', app / 'ImpactDemo.xcodeproj', '--scheme', 'ImpactDemo', '--test-plan', 'AllTests', '--configuration', 'Debug',
        '--destination', args.destination, '--xcodebuild-arg=-skipMacroValidation', '--xcodebuild-arg=COMPILATION_CACHE_ENABLE_CACHING=' + args.cache_setting,
        '--xcodebuild-arg=ONLY_ACTIVE_ARCH=YES', '--xcodebuild-arg=ARCHS=arm64', '--xcodebuild-arg=-jobs', '--xcodebuild-arg=3',
        '--xcodebuild-arg=-enableCodeCoverage', '--xcodebuild-arg=NO']
    retained = work / 'retained'
    graph, report = retained / 'head-graph.json', work / 'capture.json'
    if not graph.exists():
        run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--build-time-sil', ROOT / 'Scripts/capture-build.py',
            '--retain-build', retained, '--format', 'json', '--output', report, cwd=app)
    def audit(allow_rejection=False):
        result = subprocess.run([str(tool), 'runtime-audit', '--graph', str(graph)], cwd=app, text=True, capture_output=True)
        # Cached source inputs are rechecked when the graph is loaded, before
        # runtime-audit can emit JSON. Preserve that rejection for mutation controls.
        if allow_rejection and result.returncode:
            return dict(verified=False, failure=result.stderr.strip())
        result.check_returncode()
        return json.loads(result.stdout)['clangInputs']
    positive = audit()
    (work / 'audit.json').write_text(json.dumps(positive, indent=2))
    assert positive['verified'], positive
    assert any('fixture-macros' in p for p in positive['packageCheckouts']), positive
    assert any('swift-syntax' in p for p in positive['packageCheckouts']), positive
    fresh = json.loads(report.read_text())
    saved = json.loads(run(tool, 'select', *options, '--base', 'HEAD~1', '--head', 'HEAD', '--head-only', '--head-graph', graph, '--format', 'json', cwd=app))
    assert saved['selectedTests'] == fresh['selectedTests']
    verified = json.loads(run(tool, 'verify-build', *options, '--report', report, '--head-graph', graph, cwd=app))
    seal = json.loads((retained / 'SILCapture/build.json').read_text())
    drivers = seal['drivers']
    cached = sum('-cache-compile-job' in invocation for invocation in drivers.values())
    assert cached == (len(drivers) if args.cache_setting == 'YES' else 0), drivers
    host_sdks = {str(Path(invocation[i + 1]).resolve()) for invocation in drivers.values()
                 for i, word in enumerate(invocation[:-1]) if word == '-sdk' and '/MacOSX.platform/' in invocation[i + 1]}
    assert host_sdks, 'Fixture did not compile a host macro'
    for sdk in host_sdks:
        assert any(path.startswith(sdk + '/') for path in seal['systemClangInputs']), 'Missing host SDK seal: ' + sdk
    files = seal['packageClangInputs']['files']
    assert any(p.endswith('_SwiftSyntaxCShims/include/module.modulemap') for p in files), 'Missing tracked map'
    maps = list((retained / 'DerivedData/Build/Intermediates.noindex').glob('GeneratedModuleMaps-*/NativeShim.modulemap'))
    assert len(maps) == 1, maps
    header = retained / 'DerivedData/SourcePackages/checkouts/fixture-macros/Sources/NativeShim/include/Value.h'
    controls = {}
    original = header.read_bytes()
    with writable(header):
        try:
            header.write_bytes(original + b'\nint changed(void);\n')
            controls['changedHeader'] = audit(allow_rejection=True)
            assert not controls['changedHeader']['verified'] and 'Value.h' in controls['changedHeader']['failure']
        finally: header.write_bytes(original)
    added = header.with_name('Added.h')
    with writable(added.parent):
        try:
            added.write_text('int added(void);')
            controls['addedUmbrellaMember'] = audit(allow_rejection=True)
            assert not controls['addedUmbrellaMember']['verified'] and 'inventory changed' in controls['addedUmbrellaMember']['failure']
        finally: added.unlink(missing_ok=True)
    original_map = maps[0].read_bytes()
    with writable(maps[0]):
        try:
            maps[0].write_bytes(original_map + b'\nextern module Other "/external/module.modulemap"\n')
            controls['substitutedMap'] = audit(allow_rejection=True)
            assert not controls['substitutedMap']['verified'] and 'NativeShim.modulemap' in controls['substitutedMap']['failure']
        finally: maps[0].write_bytes(original_map)
    assert audit()['verified']
    result = dict(fresh=positive, savedReviewAgrees=True, productsVerified=True, selectedTests=verified['selectedTests'], controls=controls,
                  cacheSetting=args.cache_setting, cachedDrivers=cached, driverCount=len(drivers), hostSDKs=sorted(host_sdks))
    (work / 'results.json').write_text(json.dumps(result, indent=2))
    print('Verified tracked and generated maps; all mutation controls rejected:', work, flush=True)


if __name__ == '__main__': main()
