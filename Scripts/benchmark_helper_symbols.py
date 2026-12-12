#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Compare helper membership scans and the index in separate release processes.

Build the release test bundle first. Measures the same queries against each
inventory, including index construction. Never builds or executes consumer tests.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--graph', type=Path)
p.add_argument('--helpers', type=Path, help='JSON array of exact helper keys for the real graph')
p.add_argument('--output', type=Path, required=True)
p.add_argument('--samples', type=int, default=3)
a = p.parse_args()
if a.samples < 1 or (a.helpers and not a.graph):
    p.error('Use positive samples; --helpers requires --graph')
a.output.mkdir(parents=True, exist_ok=False)
directory = a.output.resolve()
workloads = [(f'generated-{count}', dict(nodes=str(count))) for count in [10000, 100000]]
if a.graph:
    real = dict(input=str(a.graph.resolve(strict=True)))
    if a.helpers:
        real['helpers'] = str(a.helpers.resolve(strict=True))
    workloads.insert(0, ('consumer', real))
results, inventories = [], {}
for workload, inputs in workloads:
    for sample in range(1, a.samples + 1):
        for mode in (['reference', 'indexed'] if sample % 2 else ['indexed', 'reference']):
            name = f'{workload}-{mode}-{sample}'
            metrics = directory / (name + '.json')
            config = directory / (name + '-config.json')
            config.write_text(json.dumps(dict(inputs, mode=mode, output=str(metrics))))
            env = dict(os.environ, IMPACT_HELPER_SYMBOL_BENCHMARK=str(config))
            with (directory / (name + '.log')).open('wb') as log:
                subprocess.run(['swift', 'test', '-c', 'release', '--skip-build', '--filter', 'helperSymbolMembershipBenchmark'],
                               env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
            result = json.loads(metrics.read_text())
            inventory = {key: result.pop(key) for key in ['functions', 'queries', 'memberships']}
            if workload in inventories:
                assert inventories[workload] == inventory, f'Membership parity failed: {name}'
            inventories[workload] = inventory
            result.update(workload=workload, sample=sample)
            results.append(result)
            (directory / 'results.json').write_text(json.dumps(dict(inventories=inventories, operations=results)))
            event = next(e for e in result['events'] if e['phase'] == 'membership')
            digest = hashlib.sha256(json.dumps(inventory, sort_keys=True).encode()).hexdigest()
            print(name, f"{event['seconds']:.6f}s", f"RSS={event.get('processPeakBytes')}", digest, flush=True)
