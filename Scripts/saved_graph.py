# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Read either saved graph format through the analyzer's validated decoder."""
import json
import subprocess


def read_graph(tool, path):
    return json.loads(subprocess.check_output([
        str(tool), 'graph', '--head-graph', str(path), '--format', 'json',
    ]))
