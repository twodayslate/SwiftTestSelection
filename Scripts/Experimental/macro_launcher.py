# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Opt-in, sealed CoreFoundation encoding bootstrap for executable macros.

The compiler may launch plugins with an empty environment. Restore only the
explicitly requested encoding, inside the unchanged compiler sandbox, before
Foundation initializes. Never rewrite a plugin or an installed toolchain.
"""
import fcntl
import hashlib
import json
import os
import platform
from pathlib import Path
import re
import subprocess


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def encoding_policy(environment):
    requested = environment.get('IMPACT_CAPTURE_MACRO_TEXT_ENCODING')
    if requested is None:
        return None
    value = environment.get('__CF_USER_TEXT_ENCODING') if requested == 'inherit' else requested
    if (not isinstance(value, str) or not re.fullmatch(r'0x[0-9a-fA-F]+:0x[0-9a-fA-F]+:0x[0-9a-fA-F]+', value)
            or int(value.split(':')[0], 16) != os.getuid()):
        raise ValueError('Macro text encoding must be an explicit hex triple for the current UID')
    return value


def activity_policy(environment):
    value = environment.get('IMPACT_CAPTURE_MACRO_ACTIVITY_MODE')
    if value is None:
        return None
    if value != 'disable' or encoding_policy(environment) is None:
        raise ValueError('Macro activity mode requires disable and an explicit encoding bootstrap')
    return value


def log_policy(environment):
    value = environment.get('IMPACT_CAPTURE_MACRO_LOG_MODE')
    if value is None:
        return None
    if value != 'disable' or encoding_policy(environment) is None:
        raise ValueError('Macro log mode requires disable and an explicit encoding bootstrap')
    return value


def launcher_source(binary, encoding, activity=None, log=None):
    # Encode every path byte, including Unicode, without C escape ambiguity.
    # The native launcher links only libSystem, before Foundation loads.
    binary_literal = '"' + ''.join('\\x%02x' % byte for byte in str(binary).encode('utf-8')) + '"'
    return ('#include <stdlib.h>\n#include <unistd.h>\n'
            'int main(int argc, char **argv) {\n'
            '  if (setenv("__CF_USER_TEXT_ENCODING", ' + json.dumps(encoding) + ', 1)) return 126;\n'
            + ('  if (setenv("OS_ACTIVITY_MODE", "disable", 1)) return 126;\n' if activity == 'disable' else '') +
            ('  if (setenv("OS_LOG_DISABLE", "YES", 1)) return 126;\n' if log == 'disable' else '') +
            '  argv[0] = ' + binary_literal + ';\n'
            '  execv(argv[0], argv);\n  return 127;\n}\n')


def prepare(arguments, directory, capture, compiler, encoding, activity=None, log=None):
    if (activity not in [None, 'disable'] or log not in [None, 'disable']
            or ((activity is not None or log is not None) and encoding is None)):
        raise ValueError('Unsupported macro activity/log bootstrap')
    if encoding is None:
        return list(arguments)
    result = list(arguments)
    for index, argument in enumerate(arguments):
        flag, equal, operand = argument.partition('=')
        if flag not in ['-load-plugin-executable', '-load-resolved-plugin']:
            continue
        if not equal:
            operand_index = index + 1
            if operand_index < len(arguments) and arguments[operand_index] == '-Xfrontend':
                operand_index += 1
            if operand_index == len(arguments):
                raise ValueError('Missing executable macro operand')
            operand = arguments[operand_index]
        resolved = flag == '-load-resolved-plugin'
        if resolved:
            parts = operand.split('#')
            if len(parts) != 3 or not (parts[0] or parts[1]) or not parts[2]:
                raise ValueError('Malformed resolved plugin operand')
            # Library/server pairs retain SDK loading and sandbox behavior.
            # Only standalone executable macros need this bootstrap.
            if parts[0]:
                continue
            binary, module = parts[1:]
            separator = '#'
        else:
            binary, separator, module = operand.rpartition('#')
        if not separator or not module:
            raise ValueError('Missing executable macro module')
        binary = (Path(directory) / binary).resolve(strict=True)
        binary_hash = digest(binary)
        key = hashlib.sha256(json.dumps([str(binary), binary_hash, encoding, activity, log]).encode()).hexdigest()
        folder = Path(capture).parent / 'macro-launchers' / key
        folder.mkdir(parents=True, exist_ok=True)
        with (folder / 'lock').open('w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            source, launcher, receipt = folder / 'launcher.c', folder / 'launcher', folder / 'receipt.json'
            text = launcher_source(binary, encoding, activity, log)
            if receipt.exists():
                record = json.loads(receipt.read_text())
                if (source.read_text() != text or record['binarySHA256'] != binary_hash
                        or record['launcherSHA256'] != digest(launcher) or record['sourceSHA256'] != digest(source)):
                    raise ValueError('Changed macro launcher or original binary')
            else:
                source.write_text(text)
                if platform.system() != 'Darwin' or platform.machine() not in ['arm64', 'x86_64']:
                    raise ValueError('Macro text encoding bootstrap requires a supported macOS host')
                sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
                # Xcode sets SDKROOT to the destination SDK. A macro plugin is
                # a host program even when the compiled source targets iOS.
                subprocess.run([str(Path(compiler).parent / 'clang'), '-target', platform.machine() + '-apple-macosx13.0',
                                '-isysroot', sdk, str(source), '-o', str(launcher)], check=True)
                record = dict(version=3 if log is not None else 2 if activity is not None else 1, binary=str(binary), binarySHA256=binary_hash,
                              launcher=str(launcher), launcherSHA256=digest(launcher),
                              source=str(source), sourceSHA256=digest(source), textEncoding=encoding, activityMode=activity, logMode=log)
                receipt.write_text(json.dumps(record, indent=2) + '\n')
        replacement = ('#' if resolved else '') + str(launcher) + '#' + module
        if equal:
            result[index] = flag + '=' + replacement
        else:
            result[operand_index] = replacement
    return result


def receipts(capture, encoding, activity=None, log=None):
    result = {}
    for path in sorted((Path(capture).parent / 'macro-launchers').glob('*/receipt.json')):
        record = json.loads(path.read_text())
        version = 3 if log is not None else 2 if activity is not None else 1
        if (activity not in [None, 'disable'] or log not in [None, 'disable'] or record['version'] != version or encoding is None
                or record['textEncoding'] != encoding or record.get('activityMode') != activity or record.get('logMode') != log):
            raise ValueError('Macro launcher bootstrap differs from the captured build policy')
        if Path(record['source']).read_text() != launcher_source(record['binary'], encoding, activity, log):
            raise ValueError('Macro launcher source differs from the closed bootstrap')
        for key in ['binary', 'source', 'launcher']:
            file = Path(record[key])
            if file.is_symlink() or str(file.resolve(strict=True)) != str(file) or digest(file) != record[key + 'SHA256']:
                raise ValueError('Changed or unbounded macro launcher input: ' + str(file))
        result[str(path.resolve())] = digest(path)
    return result
