#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from capture_inputs import package_clang_snapshot, linked_input_snapshot, platform_link_resolution, system_clang_snapshot


class ClangInputsTests(unittest.TestCase):
    def test_package_bytes_membership_and_pin_are_bound(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            source, derived = root / 'source', root / 'DerivedData'
            source.mkdir()
            package = derived / 'SourcePackages/checkouts/shims'
            package.mkdir(parents=True)
            header = package / 'Value.h'
            header.write_text('int value(void);')
            def git(*args): return subprocess.check_output(['git', *args], cwd=package, text=True).strip()
            git('init', '-q'); git('add', '.')
            git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'pin')
            pin = source / 'Package.resolved'
            pin.write_text(json.dumps(dict(version=3, pins=[dict(identity='shims', kind='remoteSourceControl', state=dict(revision=git('rev-parse', 'HEAD')))])))
            def snapshot(): return package_clang_snapshot(source, derived)
            good = snapshot()
            self.assertEqual(good['files'], {str(header): hashlib.sha256(header.read_bytes()).hexdigest()})
            self.assertEqual(good['failures'], {})
            original = pin.read_text()
            resolution = json.loads(original)
            resolution['pins'].append('invalid trailing pin')
            pin.write_text(json.dumps(resolution))
            self.assertEqual(snapshot(), dict(files={}, failures={}))
            pin.write_text(original)
            fixture = source / 'Fixtures/InvalidResolution/Package.resolved'
            fixture.parent.mkdir(parents=True)
            fixture.write_text('{"pins":["invalid-fixture"]}')
            self.assertEqual(snapshot(), good)
            read_bytes = Path.read_bytes
            def unreadable(path):
                if path == fixture: raise PermissionError('unreadable resolution fixture')
                return read_bytes(path)
            with patch.object(Path, 'read_bytes', unreadable):
                self.assertEqual(snapshot(), good)
            fixture.unlink()
            fixture.symlink_to(source / 'Missing.resolved')
            self.assertEqual(snapshot(), good)
            fixture.unlink()
            pin.write_text(pin.read_text().replace('remoteSourceControl', 'localSourceControl'))
            self.assertEqual(snapshot(), good)
            header.write_text('int changed(void);')
            self.assertEqual(snapshot()['files'], {})
            self.assertIn(str(header), snapshot()['failures']['shims'])
            header.write_text('int value(void);')
            extra = package / 'New.h'
            extra.write_text('added umbrella member')
            self.assertEqual(snapshot()['files'], {})
            extra.unlink()
            header.unlink(); header.symlink_to(pin)
            self.assertEqual(snapshot()['files'], {})
            header.unlink(); header.write_text('int value(void);')
            self.assertEqual(snapshot(), good)
            pin.write_text(pin.read_text().replace(git('rev-parse', 'HEAD'), '0' * 40))
            self.assertEqual(snapshot()['files'], {})

    def test_malformed_resolution_shapes_are_optional(self):
        invalid = [None, [], {}, {'pins': None}, {'pins': 'invalid'}, {'pins': {}},
                   {'pins': [None]}, {'pins': ['invalid']}, {'pins': [[]]}]
        for identity, state in [(None, {}), ([], {}), ('shims', None), ('shims', []),
                                ('shims', {'revision': []}), ('shims', {'revision': {}}),
                                ('shims', {'revision': 1})]:
            invalid.append(dict(pins=[dict(kind='remoteSourceControl', identity=identity, state=state)]))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            pin = root / 'Package.resolved'
            for value in invalid:
                with self.subTest(value=value):
                    pin.write_text(json.dumps(value))
                    self.assertEqual(package_clang_snapshot(root, root / 'DerivedData'), dict(files={}, failures={}))
            pin.write_text('{invalid JSON')
            self.assertEqual(package_clang_snapshot(root, root / 'DerivedData'), dict(files={}, failures={}))

    def test_link_map_objects_and_image_are_sealed_without_directory_search(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            image, obj, compiler, linkmap = [root / x for x in ['Image', 'Input.o', 'clang', 'Image.map']]
            for path in [image, obj, compiler]: path.write_bytes(path.name.encode())
            linkmap.write_text(f'# Path: {image}\n# Object files:\n[ 0] linker synthesized\n[ 1] {obj}\n[ 2] /usr/lib/system/libdyld.dylib\n# Sections:\n')
            log = f'Ld {image} normal\n    cd {root}\n    {compiler} -Xlinker -map -Xlinker {linkmap} -o {image}\n'
            proof = linked_input_snapshot(log, root)[str(image)]
            self.assertEqual(set(proof['files']), set(map(str, [image, obj, compiler, linkmap])))
            obj.write_bytes(b'changed')
            self.assertNotEqual(proof['files'], linked_input_snapshot(log, root)[str(image)]['files'])
            obj.unlink()
            self.assertIn(str(obj), linked_input_snapshot(log, root)[str(image)]['failure'])
            linkmap.write_text(linkmap.read_text().replace(str(image), '/other/Image'))
            self.assertIn('map/image mismatch', linked_input_snapshot(log, root)[str(image)]['failure'])

    def test_embedded_link_sections_are_sealed_for_every_driver_forwarding_form(self):
        import shlex
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            image, obj, compiler, linkmap, entitlements, der = [root / name for name in
                ['Image', 'Input.o', 'clang', 'Image.map', 'Image-Simulated.xcent', 'Image-Simulated.xcent.der']]
            for path in [image, obj, compiler, entitlements, der]: path.write_bytes(path.name.encode())
            linkmap.write_text(f'# Path: {image}\n# Object files:\n[ 0] {obj}\n# Sections:\n')
            sections = ['-sectcreate', '__TEXT', '__entitlements', str(entitlements),
                        '-sectcreate', '__TEXT', '__ents_der', str(der)]
            forms = [sections, [word for part in sections for word in ['-Xlinker', part]],
                     [word for part in sections for word in ['-Xclang-linker', part]],
                     ['-Wl,' + ','.join(sections)]]
            for flags in forms:
                with self.subTest(flags=flags):
                    args = [str(compiler), '-map', str(linkmap), '-o', str(image)] + flags
                    log = f'Ld {image} normal\n cd {root}\n ' + shlex.join(args) + '\n'
                    proof = linked_input_snapshot(log, root)[str(image)]
                    self.assertEqual(set(proof['files']), set(map(str, [image, obj, compiler, linkmap, entitlements, der])))
                    self.assertEqual(proof['files'][str(entitlements)], hashlib.sha256(entitlements.read_bytes()).hexdigest())
                    original = der.read_bytes()
                    der.write_bytes(b'changed section')
                    self.assertNotEqual(proof['files'], linked_input_snapshot(log, root)[str(image)]['files'])
                    der.write_bytes(original)
            def snapshot(operands):
                args = [str(compiler), '-map', str(linkmap), '-o', str(image)] + operands
                return linked_input_snapshot(f'Ld {image} normal\n cd {root}\n ' + shlex.join(args) + '\n', root)[str(image)]
            for operands in [sections[:-1], ['-sectcreate', '__TEXT', '__entitlements', 'relative.xcent']]:
                self.assertIn('section', snapshot(operands)['failure'])
            der.unlink()
            self.assertIn(str(der), snapshot(sections)['failure'])

    def test_xctest_reexport_requires_exact_platform_and_no_redirects(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            developer = root / 'Xcode/Contents/Developer'
            compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/clang'
            platform = developer / 'Platforms/iPhoneSimulator.platform'
            sdk = platform / 'Developer/SDKs/Test.sdk'
            framework = platform / 'Developer/Library/Frameworks/XCTest.framework'
            target = platform / 'Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore'
            framework.mkdir(parents=True); sdk.mkdir(parents=True)
            compiler.parent.mkdir(parents=True); compiler.write_bytes(b'clang')
            target.parent.mkdir(parents=True); target.write_bytes(b'XCTestCore')
            alias = str(framework) + '/../../PrivateFrameworks//XCTestCore.framework/XCTestCore'
            words = ['-isysroot', str(sdk)]
            self.assertEqual(platform_link_resolution(alias, str(compiler), words), str(target))
            swift = compiler.with_name('swiftc')
            swift.write_bytes(b'swift frontend')
            self.assertEqual(platform_link_resolution(alias, str(swift), ['-sdk', str(sdk)]), str(target))
            for executable, flags in [(swift, words), (compiler, ['-sdk', str(sdk)]),
                                      (swift, ['-sdk', str(sdk), '-isysroot', str(sdk)])]:
                with self.assertRaisesRegex(ValueError, 'Missing selected platform'):
                    platform_link_resolution(alias, str(executable), flags)
            image, linkmap = root / 'Image', root / 'Image.map'
            image.write_bytes(b'image')
            linkmap.write_text(f'# Path: {image}\n# Object files:\n[ 0] {alias}\n# Sections:\n')
            log = f'Ld {image} normal\n cd {root}\n {compiler} -isysroot {sdk} -map {linkmap} -o {image}\n'
            proof = linked_input_snapshot(log, root)[str(image)]
            self.assertEqual(proof['resolutions'], {alias: str(target)})
            self.assertIn(str(target), proof['files'])
            target.write_bytes(b'changed')
            self.assertNotEqual(proof['files'], linked_input_snapshot(log, root)[str(image)]['files'])
            for candidate in [alias.replace('//', '/'), alias.replace('XCTest.framework', 'Lookalike.framework'),
                              alias.replace('iPhoneSimulator.platform', 'Other.platform')]:
                with self.assertRaises(ValueError): platform_link_resolution(candidate, str(compiler), words)
            framework.rmdir(); framework.symlink_to(sdk, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, 'Redirected'):
                platform_link_resolution(alias, str(compiler), words)
            self.assertIn('Redirected', linked_input_snapshot(log, root)[str(image)]['failure'])

    def test_swift_link_response_files_seal_every_object_and_reject_hidden_options(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            image, obj, unused, frontend, linkmap, response = [root / x for x in
                ['Image', 'Input.o', 'DeadStripped.o', 'swift-frontend', 'Image.map', 'Image.LinkFileList']]
            for path in [image, obj, unused, frontend]: path.write_bytes(path.name.encode())
            compiler = root / 'swiftc'
            compiler.symlink_to(frontend.name)
            response.write_text(f'{obj}\n{unused}\n')
            linkmap.write_text(f'# Path: {image}\n# Object files:\n[ 0] linker synthesized\n[ 1] {obj}\n# Sections:\n')
            log = f'Ld {image} normal\n cd {root}\n {compiler} @{response} -Xlinker -map -Xlinker {linkmap} -o {image}\n'
            proof = linked_input_snapshot(log, root)[str(image)]
            self.assertEqual(set(proof['files']), set(map(str, [image, obj, unused, frontend, linkmap, response])))
            response.write_text(f'{obj}\n-alias _project _dlsym\n')
            self.assertIn('response operand', linked_input_snapshot(log, root)[str(image)]['failure'])
            response.write_text('')
            self.assertIn('Empty Swift link response', linked_input_snapshot(log, root)[str(image)]['failure'])
            response.write_text(f'@{root / "Nested.LinkFileList"}\n')
            self.assertIn('response operand', linked_input_snapshot(log, root)[str(image)]['failure'])
            response.unlink()
            self.assertIn(str(response), linked_input_snapshot(log, root)[str(image)]['failure'])

    def test_system_map_snapshot_retains_selected_build_bytes(self):
        with tempfile.TemporaryDirectory() as folder:
            developer = Path(folder).resolve() / 'Developer'
            compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
            sdk = developer / 'Platforms/iPhoneSimulator.platform/Developer/SDKs/Test.sdk'
            modulemap = sdk / 'usr/include/module.modulemap'
            modulemap.parent.mkdir(parents=True); modulemap.write_text('module Test {}')
            note = modulemap.with_name('Test.apinotes')
            note.write_text('Name: Test')
            settings = json.dumps([dict(buildSettings=dict(SDKROOT=str(sdk)))])
            host = developer / 'Platforms/MacOSX.platform/Developer/SDKs/Host.sdk'
            host.mkdir(parents=True)
            with patch('capture_inputs.subprocess.check_output', return_value=str(host) + '\n'):
                before = system_clang_snapshot(settings, compiler)
                self.assertEqual(before, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in [modulemap, note]})
                modulemap.write_text('module Changed {}')
                self.assertNotEqual(before, system_clang_snapshot(settings, compiler))

    def test_system_map_snapshot_includes_unlisted_host_sdk(self):
        with tempfile.TemporaryDirectory() as folder:
            developer = Path(folder).resolve() / 'Developer'
            compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
            target = developer / 'Platforms/iPhoneSimulator.platform/Developer/SDKs/Target.sdk'
            host = developer / 'Platforms/MacOSX.platform/Developer/SDKs/Host.sdk'
            paths = [target / 'usr/include/module.modulemap', host / 'usr/include/module.modulemap',
                     host / 'usr/include/Host.apinotes', host.parent.parent / 'Library/Frameworks/Test.framework/Modules/module.modulemap']
            for path in paths:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(str(path))
            # Xcode lists scheme targets here, but macro dependencies use the host SDK.
            settings = json.dumps([dict(buildSettings=dict(SDKROOT=str(target)))])
            with patch('capture_inputs.subprocess.check_output', return_value=str(host) + '\n') as lookup:
                before = system_clang_snapshot(settings, compiler)
                self.assertEqual(before, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths})
                self.assertEqual(lookup.call_args.args[0], ['xcrun', '--sdk', 'macosx', '--show-sdk-path'])
                self.assertEqual(lookup.call_args.kwargs['env']['DEVELOPER_DIR'], str(developer))
                alias = developer.with_name('SelectedXcode')
                alias.symlink_to(developer, target_is_directory=True)
                alias_settings = settings.replace(str(developer), str(alias))
                self.assertEqual(before, system_clang_snapshot(alias_settings, str(compiler).replace(str(developer), str(alias))))
                paths[1].write_text('changed host map')
                self.assertNotEqual(before, system_clang_snapshot(settings, compiler))
                before = system_clang_snapshot(settings, compiler)
                paths[2].write_text('changed host API notes')
                self.assertNotEqual(before, system_clang_snapshot(settings, compiler))

    def test_system_map_snapshot_rejects_host_sdk_from_another_xcode(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            compiler = root / 'Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
            host = root / 'Other/Platforms/MacOSX.platform/Developer/SDKs/Host.sdk'
            host.mkdir(parents=True)
            with patch('capture_inputs.subprocess.check_output', return_value=str(host) + '\n'):
                with self.assertRaisesRegex(ValueError, 'host SDK'):
                    system_clang_snapshot('[]', compiler)


if __name__ == '__main__': unittest.main()
