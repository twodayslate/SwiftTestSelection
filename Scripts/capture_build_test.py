#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Capture reuse regressions; no Xcode or test execution required."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest

capture = runpy.run_path(str(Path(__file__).with_name('capture-build.py')))
select_manifests = capture['select_manifests']


class XcodebuildArgumentTests(unittest.TestCase):
    def test_delimiter_appends_ordered_tokens_without_parsing_them_as_helper_options(self):
        common = ['--session', '/tmp/session', '--context', 'fixture', '--project', '/tmp/App.xcodeproj',
                  '--scheme', 'App', '--destination', 'platform=macOS', '--derived-data', '/tmp/DerivedData']
        extra = ['-skipMacroValidation', '-jobs', '3', 'CUSTOM_SETTING=with spaces;$(literal)']
        cases = [([], []), (['--'], []), (['--', *extra], extra),
                 (['--xcodebuild-arg=' + extra[0], '--', *extra[1:]], extra),
                 (['--', '--help', '-h'], ['--help', '-h'])]
        for arguments, expected in cases:
            with self.subTest(arguments=arguments):
                self.assertEqual(capture['parse_arguments'](common + arguments).xcodebuild_arg, expected)

    def test_additional_tokens_allow_macro_policy_and_values_without_shell_interpretation(self):
        capture['validate_xcodebuild_arguments'](['-skipMacroValidation', '-jobs', '3', 'CUSTOM_SETTING=with spaces;$(literal)'])
        capture['validate_xcodebuild_arguments']([])

    def test_analyzer_owned_arguments_and_hidden_response_files_are_rejected(self):
        for argument in ['clean', 'build', '-derivedDataPath', '-project=Other.xcodeproj', '-only-testing:UI/Suite', '-showBuildSettings',
                         'OTHER_SWIFT_FLAGS=-O', 'MTL_COMPILER_FLAGS[sdk=iphone*]=', 'LD_GENERATE_MAP_FILE=NO', 'SWIFT_EXEC=/tmp/compiler', '@hidden-arguments', '', 'bad\narg']:
            with self.subTest(argument=argument), self.assertRaises(ValueError):
                capture['validate_xcodebuild_arguments']([argument])


class CaptureReuseTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.sequence = 0

    def test_response_files_bind_nested_flags_and_file_lists_across_reuse(self):
        working = self.root / 'Build Files'
        working.mkdir()
        drivers, directories = capture['driver_inventory'](
            'cd "Build Files"\nbuiltin-SwiftDriver -- swiftc -module-name App @outer.rsp', self.root)
        self.assertEqual(Path(directories['App']), working)
        outer, flags, sources = [working / name for name in ('outer.rsp', 'flags.rsp', 'App.SwiftFileList')]
        outer.write_text('@flags.rsp @App.SwiftFileList')
        flags.write_text('-cache-compile-job -cas-path /cache')
        sources.write_text('"A File.swift"')
        def expand(responses, prior=None):
            return list(capture['expand_arguments'](drivers['App'], working, responses, prior))
        sealed = {}
        args = expand(sealed)
        self.assertEqual(args[-4:], ['-cache-compile-job', '-cas-path', '/cache', 'A File.swift'])
        self.assertEqual(sealed, {str(p.resolve()): capture['digest'](p) for p in (outer, flags, sources)})
        self.assertEqual(expand({}, sealed), args)
        flags.write_text('-g')
        with self.assertRaisesRegex(ValueError, 'Retained compiler response file changed'):
            expand({}, sealed)
        flags.write_text('@outer.rsp')
        with self.assertRaisesRegex(ValueError, 'Recursive compiler response file'):
            expand({})

    def job(self, primaries, module='App', sources=('A.swift', 'B.swift', 'C.swift'), **overrides):
        self.sequence += 1
        record = dict(status='complete', started=self.sequence, directory=str(self.root),
                      arguments=['-module-name', module, '-Onone', '-g'],
                      sourceFiles=list(sources), primaryFiles=list(primaries),
                      sources={s: 'digest' for s in sources})
        record.update(overrides)
        path = self.root / str(self.sequence) / 'manifest.json'
        path.parent.mkdir()
        path.write_text(json.dumps(record))
        return path

    def test_repeated_full_builds_and_noop_reuse_stay_bounded(self):
        retained = set()
        for _ in range(4):
            fresh = {self.job(['A.swift']), self.job(['B.swift', 'C.swift'])}
            retained = select_manifests(fresh, retained)
            self.assertEqual(retained, fresh)
            self.assertEqual(select_manifests(set(), retained), retained)

    def test_partial_build_retains_uncovered_primaries_across_batch_changes(self):
        old_ab, old_c = self.job(['A.swift', 'B.swift']), self.job(['C.swift'])
        new_a = self.job(['A.swift'])
        retained = select_manifests({new_a}, {old_ab, old_c})
        self.assertEqual(retained, {new_a, old_ab, old_c})
        new_b = self.job(['B.swift'])
        retained = select_manifests({new_b}, retained)
        self.assertEqual(retained, {new_a, new_b, old_c})
        whole_module = self.job([])
        self.assertEqual(select_manifests({whole_module}, retained), {whole_module})

    def test_legacy_accumulated_duplicates_are_compacted_on_noop(self):
        older = {self.job(['A.swift']), self.job(['B.swift', 'C.swift'])}
        latest = {self.job(['A.swift']), self.job(['B.swift', 'C.swift'])}
        self.assertEqual(select_manifests(set(), older | latest), latest)

    def test_different_modules_and_inventories_cannot_mask_each_other(self):
        original = self.job(['A.swift'])
        other_module = self.job(['A.swift'], module='Tests')
        other_inventory = self.job(['A.swift'], sources=('A.swift', 'B.swift'))
        self.assertEqual(select_manifests({other_module, other_inventory}, {original}),
                         {original, other_module, other_inventory})

    def test_unsupported_fresh_records_remain_visible_without_superseding_coverage(self):
        original = self.job([])
        failed = self.job([], status='failed')
        optimized = self.job([], arguments=['-module-name', 'App', '-O', '-g'])
        malformed = self.job(['Missing.swift'])
        self.assertEqual(select_manifests({failed, optimized, malformed}, {original}),
                         {original, failed, optimized, malformed})

    def test_conflicting_source_hashes_remain_visible_to_provenance_validation(self):
        original, changed = self.job([]), self.job([])
        record = json.loads(changed.read_text())
        record['sources']['A.swift'] = 'different bytes'
        changed.write_text(json.dumps(record))
        self.assertEqual(select_manifests({changed}, {original}), {original, changed})


if __name__ == '__main__':
    unittest.main()
