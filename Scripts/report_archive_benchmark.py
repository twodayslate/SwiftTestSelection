#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Measure report codecs in separate processes; retain raw timing logs and exact JSON parity.

Build first: swift test -c release --filter sharedReportEvidence
Then: python3 Scripts/report_archive_benchmark.py --input /path/impact.json --output /tmp/report-benchmark
Peak RSS includes the test runner, input bytes, decoded report and codec buffers.
Generation is measured only for generated inputs, not inferred for a saved report.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--input', type=Path)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--counts', type=int, nargs='+', default=[64, 256, 1024])
    p.add_argument('--repetitions', type=int, default=3)
    a = p.parse_args()
    a.output = a.output.resolve()
    a.output.mkdir(parents=True, exist_ok=True)
    if a.repetitions < 1 or any(n < 1 for n in a.counts):
        p.error('counts and repetitions must be positive')
    results = []

    def run(label, mode, source=None, output=None, count=None):
        env = dict(os.environ, IMPACT_REPORT_CODEC=mode)
        for key, value in [('IMPACT_REPORT_INPUT', source), ('IMPACT_REPORT_OUTPUT', output), ('IMPACT_REPORT_COUNT', count)]:
            if value is not None:
                env[key] = str(value)
        command = ['/usr/bin/time', '-l', 'swift', 'test', '-c', 'release', '--skip-build',
                   '--filter', 'isolatedReportCodecBenchmark']
        load = os.getloadavg()
        start = time.monotonic()
        proc = subprocess.run(command, cwd=ROOT, env=env, text=True, capture_output=True)
        log = proc.stdout + proc.stderr
        (a.output / (label + '.log')).write_text(log)
        if proc.returncode:
            raise RuntimeError(f'{label} failed; see {a.output / (label + ".log")}')
        lines = [line.split('REPORT_BENCHMARK ', 1)[1] for line in log.splitlines() if 'REPORT_BENCHMARK ' in line]
        if len(lines) != 1:
            raise RuntimeError(f'{label}: expected one executed benchmark, got {len(lines)}')
        value = json.loads(lines[0])
        match = re.search(r'(\d+)\s+maximum resident set size', log)
        if not match:
            raise RuntimeError(f'{label}: missing peak RSS')
        value.update(label=label, peakRSSBytes=int(match[1]), processSeconds=time.monotonic() - start, loadAverage=load)
        results.append(value)
        (a.output / 'measurements.json').write_text(json.dumps(results, indent=2) + '\n')
        print(label, json.dumps(value), flush=True)

    inputs = []
    for count in a.counts:
        source = a.output / f'generated-{count}.json'
        run(f'generated-{count}-generation', 'generate', output=source, count=count)
        inputs.append((f'generated-{count}', source))
    if a.input:
        source = a.input.resolve(strict=True)
        with source.open('rb') as stream:
            if stream.read(10).startswith(b'STIREPORT'):
                p.error('--input must be a JSON report for the JSON baseline')
        inputs.append(('consumer', source))
    for name, source in inputs:
        canonical = a.output / (name + '-canonical.json')
        archive = a.output / (name + '.archive')
        restored = a.output / (name + '-restored.json')
        for i in range(a.repetitions):
            run(f'{name}-{i}-json-decode', 'json-decode', source)
            run(f'{name}-{i}-json-encode', 'json-encode', source, canonical)
            run(f'{name}-{i}-archive-encode', 'archive-encode', source, archive)
            run(f'{name}-{i}-archive-decode', 'archive-decode', archive)
        # Decode the archive and compare canonical JSON bytes, including scopes,
        # diagnostics, classifications and every execution ID.
        run(name + '-resolve', 'json-encode', archive, restored)
        def digest(path):
            with path.open('rb') as stream:
                value = hashlib.sha256()
                for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                    value.update(chunk)
                return value.hexdigest()
        assert digest(canonical) == digest(restored), name + ': semantic report mismatch'
        (a.output / (name + '-parity.json')).write_text(json.dumps(dict(
            input=str(source), inputSHA256=digest(source), archiveSHA256=digest(archive),
            canonicalSHA256=digest(canonical), restoredSHA256=digest(restored)), indent=2) + '\n')


if __name__ == '__main__':
    main()
