#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Pinned package/resource contracts and actual frontend plugin-byte evidence."""
import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from capture_inputs import MACRO_CONTRACT, macro_input_snapshot, plugin_binaries


class MacroInputsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='impact-macro-inputs-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.source = self.root / 'source'
        self.source.mkdir()
        self.derived = self.root / 'DerivedData'
        self.package = self.derived / 'SourcePackages/checkouts/example-macros'
        self.package.mkdir(parents=True)
        self.plugin = self.package / 'Plugin.swift'
        self.plugin.write_text('// syntax-only macro implementation\n')
        self.resource = self.package / 'resource.json'
        self.resource.write_text('{"value":1}\n')
        self.git('init', '-q')
        self.git('add', '.')
        self.git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'fixture')
        revision = self.git('rev-parse', 'HEAD').strip()
        (self.source / 'Package.resolved').write_text(json.dumps(dict(version=3, pins=[dict(
            identity='example-macros', kind='remoteSourceControl', state=dict(revision=revision))])))
        self.local = self.source / 'local.json'
        self.local.write_text('repository input')
        self.external = self.root / 'external.json'
        self.external.write_text('external input')
        self.contract = dict(version=1, plugins=[dict(module='ExampleMacros', package='example-macros',
            access='syntax-and-declared-files')], packages={'example-macros': revision},
            files=['local.json'], externalFiles={str(self.external): self.sha(self.external)})
        self.write_contract()

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.package, text=True)

    def sha(self, path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def write_contract(self):
        (self.source / MACRO_CONTRACT).write_text(json.dumps(self.contract))

    def snapshot(self):
        return macro_input_snapshot(self.source, self.derived)

    def test_pins_and_all_declared_bytes_are_captured(self):
        snapshot = self.snapshot()
        self.assertEqual(snapshot['modules'], {'ExampleMacros': 'example-macros'})
        for path in [self.plugin, self.resource, self.local, self.external, self.source / 'Package.resolved', self.source / MACRO_CONTRACT]:
            self.assertEqual(snapshot['files'][str(path)], self.sha(path))
        for path in [self.plugin, self.resource, self.external]:
            original = path.read_bytes()
            path.write_bytes(original + b'changed')
            with self.assertRaises(ValueError): self.snapshot()
            path.write_bytes(original)
        before = self.snapshot()
        self.local.write_text('changed repository resource')
        self.assertNotEqual(before, self.snapshot())  # pre/post build mismatch

    def test_local_source_control_requires_the_same_pin_and_bytes(self):
        resolution = self.source / 'Package.resolved'
        value = json.loads(resolution.read_text())
        value['pins'][0]['kind'] = 'localSourceControl'
        resolution.write_text(json.dumps(value))
        self.assertEqual(self.snapshot()['modules'], {'ExampleMacros': 'example-macros'})
        self.plugin.write_text('edited local package')
        with self.assertRaises(ValueError): self.snapshot()

    def test_missing_untracked_symlink_and_stale_pin_inputs_are_rejected(self):
        for path in [self.plugin, self.resource, self.local, self.external]:
            original = path.read_bytes()
            path.unlink()
            with self.assertRaises((ValueError, FileNotFoundError)): self.snapshot()
            path.symlink_to(self.source / 'Package.resolved')
            with self.assertRaises(ValueError): self.snapshot()
            path.unlink()
            path.write_bytes(original)
        extra = self.package / 'untracked.txt'
        extra.write_text('unreviewed resource')
        with self.assertRaisesRegex(ValueError, 'Untracked'): self.snapshot()
        extra.unlink()
        extra.symlink_to(self.source, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, 'symlink'): self.snapshot()
        extra.unlink()
        self.contract['packages']['example-macros'] = 'f' * 40
        self.write_contract()
        with self.assertRaisesRegex(ValueError, 'pin missing, stale or ambiguous'): self.snapshot()

    def test_unknown_reads_and_contract_shapes_are_not_inferred_safe(self):
        original = copy.deepcopy(self.contract)
        variants = [None, [], {**original, 'unknownReads': []}, {**original, 'version': True},
            {**original, 'files': ['../external.json']}, {**original, 'files': ['/absolute.json']},
            {**original, 'plugins': [{**original['plugins'][0], 'access': 'arbitrary'}]},
            {**original, 'plugins': original['plugins'] * 2},
            {**original, 'plugins': [{**original['plugins'][0], 'package': 'unknown'}]}]
        for variant in variants:
            self.contract = variant
            self.write_contract()
            with self.subTest(variant=variant), self.assertRaises(ValueError): self.snapshot()
        (self.source / MACRO_CONTRACT).unlink()
        self.assertIsNone(self.snapshot())

    def test_frontend_seals_loaded_executable_and_library_bytes(self):
        binary = self.root / 'ExampleMacros'
        binary.write_text('plugin binary')
        for flag, operand in [('-load-plugin-executable', str(binary) + '#ExampleMacros'),
                              ('-load-plugin-library', str(binary)),
                              ('-load-resolved-plugin', str(binary) + '##ExampleMacros'),
                              ('-load-resolved-plugin', '#' + str(binary) + '#ExampleMacros')]:
            for args in [[flag, operand], [flag + '=' + operand], ['-Xfrontend', flag, '-Xfrontend', operand]]:
                self.assertEqual(plugin_binaries(args, self.root), {str(binary): self.sha(binary)})
        server = self.root / 'plugin-server'
        server.write_text('server binary')
        self.assertEqual(plugin_binaries(['-load-resolved-plugin', str(binary) + '#' + str(server) + '#ExampleMacros'], self.root),
                         {str(binary): self.sha(binary), str(server): self.sha(server)})
        for value in ['#missing', '##Plugin', '#path#', 'path#server#module#extra']:
            with self.assertRaises(ValueError): plugin_binaries(['-load-resolved-plugin', value], self.root)
        # A successful compiler exit must not bless a changed loaded plugin.
        compiler = self.root / 'mutating-compiler'
        compiler.write_text('''#!/usr/bin/env python3
import pathlib, sys
args = sys.argv[1:]
pathlib.Path(args[args.index('-load-plugin-executable')+1].split('#')[0]).write_text('changed binary')
pathlib.Path(args[args.index('-sil-output-path')+1]).write_text('sil_stage canonical\\n')
''')
        compiler.chmod(0o755)
        capture = self.root / 'capture'
        subprocess.run(['python3', str(Path(__file__).with_name('capture_swiftc.py')), '-frontend', '-c',
            '-module-name', 'Consumer', str(self.plugin), '-load-plugin-executable', str(binary) + '#ExampleMacros'],
            cwd=self.root, check=True, env={**os.environ, 'IMPACT_REAL_SWIFTC': str(compiler), 'IMPACT_SIL_CAPTURE': str(capture)})
        record = json.loads(next(capture.glob('*/manifest.json')).read_text())
        self.assertEqual(record['status'], 'failed')
        self.assertIn(str(binary), record['pluginBinaries'])


if __name__ == '__main__': unittest.main()
