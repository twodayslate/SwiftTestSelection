# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Read frontend input lists, which contain one literal filename per line.

These are not shell response files: spaces, quotes and backslashes belong to
filenames. Preserve input spelling/order for supplementary output-map keys.
"""
import hashlib
import json
import os
import pathlib
import re
import stat
import subprocess


MACRO_CONTRACT = '.swift-test-selection-macro-inputs.json'


def plugin_binaries(arguments, directory):
    """Snapshot explicit binaries at the frontend that actually loads them."""
    arguments = [a for a in arguments if a != '-Xfrontend']
    result = {}
    for index, argument in enumerate(arguments):
        flag, separator, value = argument.partition('=')
        if flag not in ['-load-plugin-executable', '-load-plugin-library', '-load-resolved-plugin']:
            continue
        if not separator:
            if index + 1 == len(arguments): raise ValueError('Missing plugin binary: ' + flag)
            value = arguments[index + 1]
        values = [value]
        if flag == '-load-resolved-plugin':
            parts = value.split('#')
            if len(parts) != 3 or not (parts[0] or parts[1]) or not parts[2]:
                raise ValueError('Malformed resolved plugin operand: ' + value)
            values = [part for part in parts[:2] if part]
        elif flag == '-load-plugin-executable':
            value, separator, module = value.rpartition('#')
            if not separator or not module: raise ValueError('Missing plugin module: ' + argument)
            values = [value]
        for value in values:
            path = (pathlib.Path(directory) / value).resolve(strict=True)
            result[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
    return result


def macro_input_snapshot(root, derived):
    """An explicit consumer contract, never an inferred plugin-purity proof.

    Only pinned, byte-exact Git package files and named repository/external
    files belong to this contract. Capture checks the same universe before and
    after the head build. The frontend separately seals loaded binary bytes.
    """
    root, derived = pathlib.Path(root).resolve(), pathlib.Path(derived).resolve()
    contract = root / MACRO_CONTRACT
    if not contract.exists(): return None
    if contract.is_symlink(): raise ValueError('Macro input contract is a symlink: ' + str(contract))
    data = contract.read_bytes()
    value = json.loads(data)
    fields = {'version', 'plugins', 'packages', 'files', 'externalFiles'}
    if not isinstance(value, dict) or set(value) != fields or type(value['version']) is not int or value['version'] != 1:
        raise ValueError('Unsupported macro input contract fields/version: ' + str(contract))
    packages, plugins = value['packages'], value['plugins']
    if not isinstance(packages, dict) or not packages or not isinstance(plugins, list) or not plugins:
        raise ValueError('Macro contract requires pinned packages and explicit plugins')
    modules = {}
    for plugin in plugins:
        if (not isinstance(plugin, dict) or set(plugin) != {'module', 'package', 'access'} or
                plugin['access'] != 'syntax-and-declared-files' or
                not isinstance(plugin['module'], str) or not re.fullmatch(r'[A-Za-z_][A-Za-z_0-9]*', plugin['module']) or
                plugin['module'] in modules or not isinstance(plugin['package'], str) or plugin['package'] not in packages):
            raise ValueError('Unsupported or ambiguous macro plugin contract: ' + repr(plugin))
        modules[plugin['module']] = plugin['package']
    files = {str(contract): hashlib.sha256(data).hexdigest()}

    def record(path, expected=None):
        path = pathlib.Path(path)
        if not path.is_absolute() or path != path.resolve(strict=True) or not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError('Unbounded macro input path/symlink: ' + str(path))
        content = path.read_bytes()
        digest = hashlib.sha256(content).hexdigest()
        if expected is not None and digest != expected:
            raise ValueError('Macro input does not match declared digest: ' + str(path))
        files[str(path)] = digest
        return content

    pins = {}
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = [n for n in dirs if n != '.git' and not (pathlib.Path(directory) / n).is_symlink()]
        if 'Package.resolved' not in names: continue
        path = pathlib.Path(directory) / 'Package.resolved'
        resolution = json.loads(record(path))
        if resolution.get('version') not in [2, 3]: raise ValueError('Unsupported macro package resolution: ' + str(path))
        for pin in resolution['pins']:
            identity = pin['identity']
            if pin.get('kind') in ['remoteSourceControl', 'localSourceControl']:
                pins.setdefault(identity, set()).add(pin['state'].get('revision'))
    package_roots = {}
    for identity, revision in packages.items():
        if (not isinstance(identity, str) or not re.fullmatch(r'[a-z0-9][a-z0-9._-]*', identity) or not isinstance(revision, str) or
                not re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', revision) or pins.get(identity) != {revision}):
            raise ValueError('Macro package pin missing, stale or ambiguous: ' + identity)
        checkout = derived / 'SourcePackages/checkouts' / identity
        if checkout != checkout.resolve(strict=True): raise ValueError('Macro package checkout is a symlink: ' + str(checkout))
        command = ['git', '--no-replace-objects', '--literal-pathspecs']
        tree = subprocess.check_output(command + ['ls-tree', '-rz', revision], cwd=checkout)
        expected_files = set()
        for entry in tree.split(b'\0'):
            if not entry: continue
            metadata, name = entry.split(b'\t', 1)
            mode, kind, blob = metadata.decode().split()
            if mode not in ['100644', '100755'] or kind != 'blob':
                raise ValueError('Unbounded macro package symlink/submodule: ' + identity + '/' + os.fsdecode(name))
            path = checkout / os.fsdecode(name)
            content = record(path)
            algorithm = hashlib.sha1 if len(blob) == 40 else hashlib.sha256
            if algorithm(b'blob ' + str(len(content)).encode() + b'\0' + content).hexdigest() != blob:
                raise ValueError('Macro package input differs from pin: ' + str(path))
            if bool(path.stat().st_mode & stat.S_IXUSR) != (mode == '100755'):
                raise ValueError('Macro package input mode differs from pin: ' + str(path))
            expected_files.add(str(path.relative_to(checkout)))
        actual_files = set()
        for directory, dirs, names in os.walk(checkout, followlinks=False):
            dirs[:] = [n for n in dirs if n != '.git']
            for n in dirs:
                if (pathlib.Path(directory) / n).is_symlink():
                    raise ValueError('Unbounded macro package directory symlink: ' + str(pathlib.Path(directory) / n))
            actual_files.update(str((pathlib.Path(directory) / n).relative_to(checkout)) for n in names if n != '.git')
        if not expected_files or actual_files != expected_files:
            raise ValueError('Untracked or missing macro package inputs: ' + identity)
        package_roots[identity] = str(checkout)
    if not isinstance(value['files'], list) or not isinstance(value['externalFiles'], dict):
        raise ValueError('Invalid macro file input declarations')
    for relative in value['files']:
        if (not isinstance(relative, str) or not relative or pathlib.PurePosixPath(relative).is_absolute() or
                any(p in ['', '.', '..'] for p in relative.split('/'))):
            raise ValueError('Macro repository input must be a bounded relative file: ' + repr(relative))
        record(root / relative)
    for path, digest in value['externalFiles'].items():
        if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
            raise ValueError('Macro external input requires an exact SHA-256: ' + path)
        record(pathlib.Path(path), digest)
    return dict(version=1, contract=str(contract), files=files, packages=package_roots, modules=modules)


def frontend_inputs(arguments, directory):
    sources = []
    primaries = []
    lists = {}
    index = 0
    while index < len(arguments):
        argument = arguments[index]
        if argument in ['-filelist', '-primary-filelist', '-primary-file']:
            index += 1
            if index == len(arguments):
                raise ValueError('Missing operand for ' + argument)
            operand = arguments[index]
            if argument == '-primary-file':
                sources.append(operand)
                primaries.append(operand)
            else:
                path = pathlib.Path(directory) / operand
                data = path.read_bytes()
                lists[str(path)] = hashlib.sha256(data).hexdigest()
                names = [name for name in data.decode('utf-8').split('\n') if name]
                if argument == '-filelist': sources.extend(names)
                else: primaries.extend(names)
        elif argument.endswith('.swift'):
            sources.append(argument)
        index += 1
    # -primary-filelist marks members of the input inventory, in input order.
    primary_set = set(primaries)
    if not primary_set.issubset(sources):
        raise ValueError('Primary files are absent from the source inventory')
    sources = list(dict.fromkeys(sources))
    return sources, [name for name in sources if name in primary_set], lists


def package_clang_snapshot(root, derived):
    """Authenticate complete pinned checkouts, including umbrella membership.

    Invalid packages remain absent from the optional proof; they never prevent
    an ordinary conservative capture. A change during the build invalidates it.
    """
    root, derived = pathlib.Path(root).resolve(), pathlib.Path(derived).resolve()
    pins = {}
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = [n for n in dirs if n != '.git' and not (pathlib.Path(directory) / n).is_symlink()]
        if 'Package.resolved' not in names: continue
        try:
            value = json.loads((pathlib.Path(directory) / 'Package.resolved').read_bytes())
            if not isinstance(value, dict) or not isinstance(value.get('pins'), list): continue
            file_pins = {}
            for pin in value['pins']:
                if not isinstance(pin, dict): raise ValueError('Invalid package pin')
                if pin.get('kind') in ['remoteSourceControl', 'localSourceControl']:
                    identity, state = pin.get('identity'), pin.get('state')
                    if not isinstance(identity, str) or not isinstance(state, dict): raise ValueError('Invalid package pin')
                    revision = state.get('revision')
                    if revision is not None and not isinstance(revision, str): raise ValueError('Invalid package revision')
                    file_pins.setdefault(identity.lower(), set()).add(revision)
            # Publish only complete files; a malformed trailing pin must not
            # leave a partial resolution in the optional package proof.
            for identity, revisions in file_pins.items():
                pins.setdefault(identity, set()).update(revisions)
        except (OSError, ValueError): continue
    files, failures = {}, {}
    for identity, revisions in sorted(pins.items()):
        if not re.fullmatch(r'[a-z0-9][a-z0-9._-]*', identity): continue
        checkout = derived / 'SourcePackages/checkouts' / identity
        if not checkout.exists(): continue
        try:
            if len(revisions) != 1: raise ValueError('Ambiguous package pin')
            revision = next(iter(revisions))
            if not isinstance(revision, str) or not re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', revision): raise ValueError('Unpinned package')
            if checkout != checkout.resolve(strict=True): raise ValueError('Symlinked package checkout')
            tree = subprocess.check_output(['git', '--no-replace-objects', 'ls-tree', '-rz', revision, '--'], cwd=checkout, stderr=subprocess.PIPE)
            package_files, expected = {}, set()
            for record in tree.split(b'\0'):
                if not record: continue
                metadata, name = record.split(b'\t', 1)
                mode, kind, blob = metadata.decode().split()
                path = checkout / os.fsdecode(name)
                if mode not in ['100644', '100755'] or kind != 'blob': raise ValueError('Package symlink/submodule: ' + str(path))
                if path != path.resolve(strict=True) or not stat.S_ISREG(path.lstat().st_mode): raise ValueError('Unbounded package input: ' + str(path))
                content = path.read_bytes()
                algorithm = hashlib.sha1 if len(blob) == 40 else hashlib.sha256
                if algorithm(b'blob ' + str(len(content)).encode() + b'\0' + content).hexdigest() != blob: raise ValueError('Package input differs from pin: ' + str(path))
                if bool(path.stat().st_mode & stat.S_IXUSR) != (mode == '100755'): raise ValueError('Package mode differs from pin: ' + str(path))
                package_files[str(path)] = hashlib.sha256(content).hexdigest()
                expected.add(str(path))
            actual = set()
            for directory, dirs, names in os.walk(checkout, followlinks=False):
                dirs[:] = [n for n in dirs if n != '.git']
                for n in dirs:
                    if (pathlib.Path(directory) / n).is_symlink(): raise ValueError('Package directory symlink')
                actual.update(str(pathlib.Path(directory) / n) for n in names if n != '.git')
            if not expected or actual != expected: raise ValueError('Added or missing package input: ' + str(checkout))
            files.update(package_files)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            failures[identity] = str(error)
    return dict(files=files, failures=failures)


def platform_link_resolution(value, compiler, words):
    """The one XCTest reexport layout, rooted in this link's toolchain/SDK."""
    driver = next((name for name in ['clang', 'swiftc'] if compiler.endswith('/Toolchains/XcodeDefault.xctoolchain/usr/bin/' + name)), None)
    marker = '/Toolchains/XcodeDefault.xctoolchain/usr/bin/' + str(driver)
    flag = '-sdk' if driver == 'swiftc' else '-isysroot'
    if driver is None or sum(words.count(name) for name in ['-sdk', '-isysroot']) != 1 or words.count(flag) != 1:
        raise ValueError('Missing selected platform for link input: ' + value)
    sdk = words[words.index(flag) + 1]
    developer = compiler[:-len(marker)]
    match = re.fullmatch(re.escape(developer) + r'/Platforms/([^/]+\.platform)/Developer/SDKs/[^/]+\.sdk', sdk)
    if not match: raise ValueError('Unsupported selected platform: ' + sdk)
    platform = developer + '/Platforms/' + match[1]
    expected = platform + '/Developer/Library/Frameworks/XCTest.framework/../../PrivateFrameworks//XCTestCore.framework/XCTestCore'
    if value != expected: raise ValueError('Unbounded link input: ' + value)
    # Check even components subsequently removed by '..'; resolving first would
    # erase redirected or missing XCTest.framework evidence.
    cursor = pathlib.Path('/')
    for part in value.split('/')[1:]:
        if part in ['', '.']: continue
        if part == '..': cursor = cursor.parent; continue
        cursor = cursor / part
        if stat.S_ISLNK(cursor.lstat().st_mode):
            raise ValueError('Redirected platform link component: ' + str(cursor))
    target = platform + '/Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore'
    if str(pathlib.Path(value).resolve(strict=True)) != target or not stat.S_ISREG(pathlib.Path(target).lstat().st_mode):
        raise ValueError('Escaping platform link input: ' + value)
    return target


def linked_input_snapshot(log, root):
    """Seal actual ld map objects with the invocation and final image identity."""
    import shlex
    result = {}
    lines = log.splitlines()
    for i, line in enumerate(lines):
        if not line.startswith('Ld ') or i + 2 >= len(lines): continue
        output, map_path = None, None
        try:
            directory = shlex.split(lines[i + 1])
            args = shlex.split(lines[i + 2])
            if len(directory) != 2 or directory[0] != 'cd' or not args: continue
            words, cursor, response_files = [], 0, []
            while cursor < len(args):
                word = args[cursor]
                if word in ['-Xlinker', '-Xclang-linker']:
                    cursor += 1
                    words.append(args[cursor])
                elif word.startswith('-Wl,'): words.extend(word[4:].split(','))
                else:
                    if word.startswith('@/') and pathlib.Path(args[0]).name == 'swiftc':
                        response_files.append(pathlib.Path(word[1:]))
                    words.append(word)
                cursor += 1
            if words.count('-map') != 1 or words.count('-o') != 1: continue
            output = pathlib.Path(words[words.index('-o') + 1])
            map_path = pathlib.Path(words[words.index('-map') + 1])
            contents = map_path.read_text()
            if '# Path: ' + str(output) not in contents.splitlines(): raise ValueError('Link map/image mismatch: ' + str(output))
            if str(output) in result: raise ValueError('Ambiguous link invocation: ' + str(output))
            files = {str(map_path): hashlib.sha256(map_path.read_bytes()).hexdigest(),
                     str(output): hashlib.sha256(output.read_bytes()).hexdigest()}
            if not args[0].startswith('/'): raise ValueError('Relative link compiler: ' + args[0])
            compiler = pathlib.Path(args[0]).resolve(strict=True)
            files[str(compiler)] = hashlib.sha256(compiler.read_bytes()).hexdigest()
            for response in response_files:
                if response.suffix != '.LinkFileList': raise ValueError('Unsupported Swift link response file: ' + str(response))
                files[str(response)] = hashlib.sha256(response.read_bytes()).hexdigest()
                operands = shlex.split(response.read_text())
                if not operands: raise ValueError('Empty Swift link response file: ' + str(response))
                for operand in operands:
                    path = pathlib.Path(operand)
                    if not path.is_absolute() or path.suffix not in ['.o', '.a']:
                        raise ValueError('Unsupported Swift link response operand: ' + operand)
                    files[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
            for flag in ['-filelist', '-dependency_info', '-add_ast_path', '-bundle_loader']:
                for pos, word in enumerate(words):
                    if word == flag:
                        auxiliary = pathlib.Path(words[pos + 1])
                        files[str(auxiliary)] = hashlib.sha256(auxiliary.read_bytes()).hexdigest()
            # ld embeds section bytes directly. Entitlements/DER inputs are not
            # ordinary objects and must be sealed even when absent from its map.
            # Capturing a section is not authorization for its runtime effects;
            # the native consumer independently validates supported sections.
            for pos, word in enumerate(words):
                if word != '-sectcreate': continue
                if pos + 3 >= len(words): raise ValueError('Incomplete embedded link section')
                section = pathlib.Path(words[pos + 3])
                if not section.is_absolute() or '..' in section.parts or section.is_symlink():
                    raise ValueError('Unverified embedded link section: ' + str(section))
                files[str(section)] = hashlib.sha256(section.read_bytes()).hexdigest()
            resolutions = {}
            in_objects = False
            for row in contents.splitlines():
                if row == '# Object files:': in_objects = True; continue
                if in_objects and row.startswith('#'): break
                if not in_objects: continue
                match = re.fullmatch(r'\[\s*\d+\]\s+(.+)', row)
                if not match: raise ValueError('Malformed object map')
                value = match[1]
                if value == 'linker synthesized': continue
                if value.startswith(('/usr/lib/', '/System/Library/')) or value.endswith('.tbd'): continue
                archive = re.fullmatch(r'(.+\.a)\(([^()]+)\)', value)
                path = pathlib.Path(archive[1] if archive else value)
                if not path.is_absolute(): raise ValueError('Relative link input: ' + str(path))
                if '..' in path.parts:
                    canonical = platform_link_resolution(value, args[0], words)
                else:
                    canonical = str(path.resolve(strict=True))
                logical = str(path)
                if logical.startswith(('/var/', '/tmp/')): logical = '/private' + logical
                if logical != canonical:
                    canonical = platform_link_resolution(value, args[0], words)
                    resolutions[value] = canonical
                    path = pathlib.Path(canonical)
                files[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
            result[str(output)] = dict(map=str(map_path), arguments=args, files=files, resolutions=resolutions)
        except (OSError, ValueError, IndexError) as error:
            if output is not None:
                result[str(output)] = dict(map=str(map_path), arguments=args, files={}, failure=str(error))
    return result


def system_clang_snapshot(settings, compiler):
    """Seal selected SDK/platform and toolchain maps across the actual build."""
    developer = pathlib.Path(compiler).parents[4].resolve()
    # -showBuildSettings lists scheme targets, omitting the macOS SDK used by
    # host macro/plugin dependencies of an iOS build. Select it from this exact
    # Xcode before compilation, and resolve it again for the post-build seal.
    host_sdk = pathlib.Path(subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'],
        env=dict(os.environ, DEVELOPER_DIR=str(developer)), text=True).strip())
    host_sdks = developer / 'Platforms/MacOSX.platform/Developer/SDKs'
    if not host_sdk.is_absolute() or host_sdk.suffix != '.sdk' or not host_sdk.is_dir() or host_sdk.resolve(strict=True).parent != host_sdks:
        raise ValueError('Unbounded host SDK for selected compiler: ' + str(host_sdk))
    roots = {pathlib.Path(compiler).parents[1] / 'lib'}
    sdks = [host_sdk] + [pathlib.Path(entry.get('buildSettings', {}).get('SDKROOT', '')) for entry in json.loads(settings)]
    for sdk in sdks:
        if not sdk.is_absolute(): continue
        sdk = sdk.resolve()
        if not str(sdk).startswith(str(developer) + '/Platforms/'):
            continue
        roots.add(sdk)
        roots.add(sdk.parent.parent / 'Library')
    files = {}
    for root in sorted(roots):
        for path in sorted(set(root.rglob('*.modulemap')) | set(root.rglob('*.apinotes'))):
            target = path.resolve(strict=True)
            if target.is_file() and str(target).startswith(str(developer) + '/'):
                files[str(target)] = hashlib.sha256(target.read_bytes()).hexdigest()
    return files
