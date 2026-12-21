#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Check argv forwarding and early validation through the real CLI and capture helper."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--tool', type=Path, required=True)
tool = parser.parse_args().tool.resolve(strict=True)

with tempfile.TemporaryDirectory(prefix='impact-xcode-arguments-') as temporary:
    root = Path(temporary).resolve()
    source = root / 'source'
    source.mkdir()
    project = source / 'App.xcodeproj'
    project.mkdir()
    (project / 'project.pbxproj').write_text('fixture')
    for args in [['init', '-q'], ['add', '.'], ['-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Fixture']]:
        subprocess.run(['git', *args], cwd=source, check=True, capture_output=True)
    binary = root / 'bin'
    binary.mkdir()
    calls = root / 'calls.jsonl'
    (binary / 'xcodebuild').write_text("""#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
args=sys.argv[1:]
with open(os.environ['IMPACT_CALLS'],'a') as f: f.write(json.dumps(args)+'\\n')
if '-showBuildSettings' in args:
 print(json.dumps([{'buildSettings': {'TARGET_NAME':'App','PRODUCT_TYPE':'com.apple.product-type.application'}}]))
elif '-showsdks' in args: print('[]')
elif '-version' in args: print('Xcode fixture')
elif 'build-for-testing' in args:
 print('MACRO_VALIDATION_BUILD_SENTINEL',flush=True)
 sys.exit(65)
else: sys.exit('Unexpected Xcode command')
""")
    (binary / 'xcodebuild').chmod(0o755)
    env = dict(os.environ, PATH=str(binary) + os.pathsep + os.environ['PATH'], IMPACT_CALLS=str(calls))
    common = ['--project', str(project), '--scheme', 'App', '--destination', 'platform=macOS']
    extra = ['-skipMacroValidation', '-jobs', '3', 'CUSTOM_SETTING=value with spaces;$(literal)']
    repeated = []
    # Both spellings preserve repeated tokens beginning with "-".
    for index, argument in enumerate(extra):
        repeated += ['--xcodebuild-arg', argument] if index % 2 else ['--xcodebuild-arg=' + argument]
    policies = [
        ('default', [], []),
        ('repeated', repeated, extra),
        ('trailing', ['--', *extra], extra),
        ('mixed', ['--xcodebuild-arg=' + extra[0], '--', *extra[1:]], extra),
        ('empty-tail', ['--'], []),
        ('trailing-help', ['--', '--help', '-h'], ['--help', '-h']),
    ]
    for capture in [False, True]:
        for name, forwarded, expected in policies:
            calls.write_text('')
            bundle = root / f'bundle-{capture}-{name}'
            command = [str(tool), 'select', *common, '--base', 'HEAD', '--head', 'HEAD', '--retain-build', str(bundle)]
            if capture:
                command += ['--head-only', '--build-time-sil', str(ROOT / 'Scripts/capture-build.py')]
            command += forwarded
            result = subprocess.run(command, cwd=source, env=env, capture_output=True, text=True)
            assert result.returncode != 0, result.stdout
            assert 'MACRO_VALIDATION_BUILD_SENTINEL' in (bundle / 'build.log').read_text()
            invocations = list(map(json.loads, calls.read_text().splitlines()))
            builds = [v for v in invocations if 'build-for-testing' in v and '-showBuildSettings' not in v]
            assert len(builds) == 1, invocations
            phases = [v for v in invocations if 'build-for-testing' in v]
            assert len(phases) >= 2
            for argv in phases:
                for token in ['-skipMacroValidation', '--help', '-h']:
                    assert (token in argv) == (token in expected), argv
                if expected:
                    start = argv.index(expected[0])
                    assert argv[start:start + len(expected)] == expected, argv
            assert not (bundle / 'complete.json').exists()
    print('PASS default, repeated, trailing and mixed argv tokens reach settings/build in ordinary and SIL-capture paths')
    print('PASS empty delimiters are accepted and trailing help tokens are forwarded')
    for invalid in [['--xcodebuild-arg'], ['--xcodebuild-arg='], ['--xcodebuild-arg', '-derivedDataPath'],
                    ['--xcodebuild-arg', 'OTHER_SWIFT_FLAGS=-O'], ['--xcodebuild-arg', 'clean'],
                    ['--xcodebuild-arg=LD_GENERATE_MAP_FILE=NO'], ['--', 'LD_GENERATE_MAP_FILE=NO'],
                    ['--', '-derivedDataPath'], ['--', 'OTHER_SWIFT_FLAGS=-O'], ['--', 'clean'], ['--', '--']]:
        calls.write_text('')
        result = subprocess.run([str(tool), 'select', *common, '--base', 'HEAD', *invalid],
                                cwd=source, env=env, capture_output=True, text=True)
        assert result.returncode != 0
        assert not calls.read_text(), result.stderr
    for forwarded in [['--xcodebuild-arg=-skipMacroValidation'], ['--', '-skipMacroValidation']]:
        no_container = subprocess.run([str(tool), 'select', '--base', 'HEAD', *forwarded],
                                      cwd=source, env=env, capture_output=True, text=True)
        assert no_container.returncode != 0 and 'Xcode options require' in no_container.stderr
    help_result = subprocess.run([str(tool), 'select', '--help', '--', '-skipMacroValidation'],
                                 cwd=source, env=env, capture_output=True, text=True)
    assert help_result.returncode == 0 and 'USAGE' in help_result.stdout
    print('PASS missing values, reserved overrides and non-Xcode use fail before invoking Xcode')
