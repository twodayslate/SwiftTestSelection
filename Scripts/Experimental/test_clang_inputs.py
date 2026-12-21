#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from capture_inputs import package_clang_snapshot, linked_input_snapshot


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
            self.assertEqual(linked_input_snapshot(log, root), {})
            linkmap.write_text(linkmap.read_text().replace(str(image), '/other/Image'))
            self.assertEqual(linked_input_snapshot(log, root), {})


if __name__ == '__main__': unittest.main()
