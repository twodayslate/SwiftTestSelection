# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from macro_launcher import digest, encoding_policy, prepare, receipts


class MacroLauncherTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='impact-macro-launch-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.capture = self.root / 'wrapper/capture'
        self.encoding = '0x%x:0x0:0x0' % os.getuid()
        clang = shutil.which('clang')
        self.assertIsNotNone(clang)
        self.compiler = str(Path(clang).resolve().with_name('swiftc'))
        source = self.root / 'plugin.c'
        source.write_text('#include <stdio.h>\n#include <stdlib.h>\nint main(int argc, char **argv) { '
                          'puts(getenv("__CF_USER_TEXT_ENCODING")); for(int i=1;i<argc;i++) puts(argv[i]); return 0; }\n')
        self.binary = self.root / 'plugin space café'
        subprocess.run([clang, str(source), '-o', str(self.binary)], check=True)

    def test_opt_in_rejects_unrelated_or_unbounded_environment(self):
        self.assertIsNone(encoding_policy({}))
        self.assertEqual(encoding_policy({'IMPACT_CAPTURE_MACRO_TEXT_ENCODING': self.encoding}), self.encoding)
        self.assertEqual(encoding_policy({'IMPACT_CAPTURE_MACRO_TEXT_ENCODING': 'inherit',
                                         '__CF_USER_TEXT_ENCODING': self.encoding}), self.encoding)
        for value in ['inherit', '', '0xdeadbeef:0x0:0x0', self.encoding + '\n', 'PATH=arbitrary']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                encoding_policy({'IMPACT_CAPTURE_MACRO_TEXT_ENCODING': value})
        args = ['-load-plugin-executable', '/missing#Plugin']
        self.assertEqual(prepare(args, self.root, self.capture, self.compiler, None), args)

    def test_native_launcher_preserves_arguments_and_records_both_binaries(self):
        for args, operand in [(['-load-plugin-executable', str(self.binary) + '#Plugin'], 1),
                              (['-Xfrontend', '-load-plugin-executable', '-Xfrontend', str(self.binary) + '#Plugin'], 3),
                              (['-load-plugin-executable=' + str(self.binary) + '#Plugin'], 0)]:
            changed = prepare(args, self.root, self.capture, self.compiler, self.encoding)
            path = changed[operand].removeprefix('-load-plugin-executable=').rsplit('#', 1)[0]
            result = subprocess.check_output([path, 'space value', '#literal'], env={}, text=True)
            self.assertEqual(result.splitlines(), [self.encoding, 'space value', '#literal'])
            self.assertEqual([a for a in args if a == '-Xfrontend'], [a for a in changed if a == '-Xfrontend'])
            self.assertNotIn('-disable-sandbox', changed)
        sealed = receipts(self.capture, self.encoding)
        self.assertEqual(len(sealed), 1)
        record = json.loads(Path(next(iter(sealed))).read_text())
        self.assertEqual(record['binarySHA256'], digest(self.binary))
        for name in ['binary', 'source', 'launcher']:
            self.assertEqual(record[name + 'SHA256'], digest(record[name]))

    def test_parallel_jobs_share_only_an_identical_complete_launcher(self):
        args = ['-load-plugin-executable', str(self.binary) + '#Plugin']
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: prepare(args, self.root, self.capture, self.compiler, self.encoding), range(4)))
        self.assertTrue(all(value == results[0] for value in results))
        self.assertEqual(len(receipts(self.capture, self.encoding)), 1)

    def test_changed_launcher_source_binary_and_encoding_are_rejected(self):
        prepare(['-load-plugin-executable', str(self.binary) + '#Plugin'], self.root, self.capture, self.compiler, self.encoding)
        record = json.loads(next((self.capture.parent/'macro-launchers').glob('*/receipt.json')).read_text())
        for key in ['binary', 'source', 'launcher']:
            path = Path(record[key]); original = path.read_bytes()
            path.write_bytes(original + b'changed')
            with self.subTest(key=key), self.assertRaises(ValueError): receipts(self.capture, self.encoding)
            path.write_bytes(original)
        with self.assertRaises(ValueError): receipts(self.capture, None)
        with self.assertRaises(ValueError): receipts(self.capture, self.encoding + '0')

    def test_resolved_plugins_use_a_host_launcher_despite_the_destination_sdk(self):
        sdk = subprocess.check_output(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'], text=True).strip()
        operand = '#' + str(self.binary) + '#Plugin'
        for arguments, index in [(['-load-resolved-plugin', operand], 1),
                                 (['-load-resolved-plugin=' + operand], 0),
                                 (['-Xfrontend', '-load-resolved-plugin', '-Xfrontend', operand], 3)]:
            with patch.dict(os.environ, {'SDKROOT': sdk}):
                changed = prepare(arguments, self.root, self.capture, self.compiler, self.encoding)
            value = changed[index].removeprefix('-load-resolved-plugin=')
            library, launcher, module = value.split('#')
            self.assertEqual((library, module), ('', 'Plugin'))
            self.assertIn('platform MACOS', subprocess.check_output(['xcrun', 'vtool', '-show-build', launcher], text=True))
            self.assertEqual(subprocess.check_output([launcher, 'resolved'], env={}, text=True).splitlines(), [self.encoding, 'resolved'])
        # The compiler's SDK library/server protocol stays untouched.
        library = ['-load-resolved-plugin', '/sdk/libMacro.dylib#/sdk/server#SDKMacro']
        self.assertEqual(prepare(library, self.root, self.capture, self.compiler, self.encoding), library)
        library_only = ['-load-resolved-plugin', '/sdk/libMacro.dylib##SDKMacro']
        self.assertEqual(prepare(library_only, self.root, self.capture, self.compiler, self.encoding), library_only)
        for value in ['#missing', '##Plugin', '#path#', 'path#server#module#extra']:
            with self.assertRaises(ValueError):
                prepare(['-load-resolved-plugin', value], self.root, self.capture, self.compiler, self.encoding)


if __name__ == '__main__': unittest.main()
