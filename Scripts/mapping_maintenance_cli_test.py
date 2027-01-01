#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Exercise read-only mapping maintenance, including partially stale features."""
import argparse
import json
import os
import pathlib
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--tool', type=pathlib.Path, required=True)
tool = parser.parse_args().tool.resolve(strict=True)
with tempfile.TemporaryDirectory(prefix='mapping-review-') as directory:
    root = pathlib.Path(directory)
    graph = root / 'graph.json'
    candidate = root / 'candidate.json'
    node = dict(id='feature', module='App', name='renamed()', regions=[dict(path='App.swift', startLine=1, endLine=1)],
                dependencies=[], uncertainties=[], resolvedDynamicDeclarations=[], dynamicDeclarations=[])
    mapping = dict(version=1, features=[dict(name='feature', symbols=['App.renamed()', 'App.oldName()'], tests=['UI/Suite'])])
    graph.write_text(json.dumps(dict(schemaVersion=4, analysisKind='xcode-sil-and-ui-mappings',
        targets=[dict(name='UI', productType='com.apple.product-type.bundle.ui-testing', sourceFiles=[])],
        tests=['UI/Suite/testOne()'], diagnostics=[], sourceSnapshots={}, modules={'UI': 'UI'}, mappings=mapping,
        dependencies=dict(schemaVersion=1, toolchain='', functions={'feature': node}, tests={}, diagnostics=[], testDiagnostics={}))))
    original = graph.read_bytes()
    command = [str(tool), 'mapping-review', '--graph', str(graph)]
    expectations = root / 'expectations.json'
    expectations.write_text('{}')
    rejected = subprocess.run(command + ['--expectations', str(expectations)], text=True, capture_output=True)
    assert rejected.returncode != 0 and 'repository-backed' in rejected.stderr, rejected.stderr
    result = subprocess.run(command, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    audit = json.loads(result.stdout)
    assert not audit['current']['valid']
    assert audit['current']['rules'][0]['unresolvedEntries'] == ['symbols: App.oldName()']
    mapping['features'][0]['symbols'] = ['App.renamed()']
    candidate.write_text(json.dumps(mapping))
    proposed = candidate.read_bytes()
    result = subprocess.run(command + ['--mappings', str(candidate)], text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    review = json.loads(result.stdout)
    assert review['proposed']['valid'] and 'preview' not in review
    assert review['proposed']['rules'][0]['matchedSymbols'] == ['App.renamed()']
    assert review['proposed']['rules'][0]['tests'] == ['UI/Suite/testOne()']
    for output in [graph, candidate]:
        rejected = subprocess.run(command + ['--mappings', str(candidate), '--output', str(output)], capture_output=True)
        assert rejected.returncode != 0
    rejected = subprocess.run(command + ['--base-graph', str(graph)], capture_output=True)
    assert rejected.returncode != 0
    assert graph.read_bytes() == original and candidate.read_bytes() == proposed
    broken = json.loads(original)
    broken['mappings'] = mapping
    diagnostic = 'Swift syntax could not be parsed completely: App.swift'
    broken['sourceSnapshots'] = {'App:App.swift': dict(units=[], inheritance={}, diagnostics=[diagnostic])}
    broken_graph = root / 'broken-source.json'
    broken_graph.write_text(json.dumps(broken))
    broken_bytes = broken_graph.read_bytes()
    result = subprocess.run([str(tool), 'mapping-review', '--graph', str(broken_graph),
                             '--mappings', str(candidate)], text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    review = json.loads(result.stdout)
    for audit in [review['current'], review['proposed']]:
        assert not audit['valid']
        assert audit['errors'] == []
        assert audit['graphDiagnostics'] == [diagnostic]
    assert broken_graph.read_bytes() == broken_bytes and candidate.read_bytes() == proposed

    repository = root / 'consumer'
    config = repository / 'Config'
    config.mkdir(parents=True)
    subprocess.run(['git', 'init', '-q', repository], check=True)
    active = config / 'policy.json'
    active.write_bytes(proposed)
    alias = root / 'policy-link.json'
    alias.symlink_to(active)
    capture = json.loads(original)
    capture['buildArtifact'] = dict(schemaVersion=1, id='fixture', revision='HEAD', toolchain='fixture',
        context=dict(container='project', path='Fixture.xcodeproj', scheme='Fixture',
                     destination='fixture', mappings='Config/policy.json'),
        buildLogDigest='log', buildSettingsDigest='settings', productsDirectory='', xctestrun='', products={})
    graph.write_text(json.dumps(capture))
    retained = root / 'retained'
    seal = retained / 'SILCapture/build.json'
    source = retained / 'source/App.swift'
    manifest = retained / 'source-export.json'
    settings = retained / 'build-settings.json'
    log = retained / 'build.log'
    depfile = retained / 'DerivedData/Build/Intermediates.noindex/Module.d'
    retained_inputs = [seal, source, manifest, settings, log, depfile]
    for file in retained_inputs:
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(b'retained input')
    capture['buildArtifact']['productsDirectory'] = str(retained / 'DerivedData/Build/Products')
    graph.write_text(json.dumps(capture))
    source_alias = root / 'exported-source'
    source_alias.symlink_to(source.parent, target_is_directory=True)
    hardlink = root / 'same-source.swift'
    os.link(source, hardlink)
    for output in [*retained_inputs, source_alias / source.name, source_alias / 'missing.json',
                   source_alias / '..' / manifest.name, hardlink]:
        rejected = subprocess.run(command + ['--repository', str(repository), '--base', 'HEAD', '--mappings',
                                  str(candidate), '--output', str(output)], text=True, capture_output=True)
        assert rejected.returncode != 0 and 'Review output must differ' in rejected.stderr, (output, rejected.stderr)
    assert all(file.read_bytes() == b'retained input' for file in retained_inputs)
    # A manual capture may use DerivedData inside the checkout. Its parent
    # remains a normal location for an audit report.
    manual = root / 'manual.json'
    manual_capture = json.loads(graph.read_bytes())
    manual_capture['buildArtifact']['productsDirectory'] = str(repository / 'DerivedData/Build/Products')
    manual.write_text(json.dumps(manual_capture))
    manual_report = repository / 'reports/manual-review.json'
    subprocess.run([command[0], 'mapping-review', '--graph', str(manual), '--output', str(manual_report)], check=True)
    assert 'valid' in json.loads(manual_report.read_bytes())['current']
    base_graph = root / 'base.json'
    base_bundle = root / 'retained-base'
    base_source = base_bundle / 'source/Historical.swift'
    base_source.parent.mkdir(parents=True)
    base_source.write_text('struct Historical {}')
    base_capture = json.loads(graph.read_bytes())
    base_capture['buildArtifact']['productsDirectory'] = str(base_bundle / 'DerivedData/Build/Products')
    base_graph.write_text(json.dumps(base_capture))
    paired = command + ['--repository', str(repository), '--base', 'HEAD', '--mappings', str(candidate), '--base-graph', str(base_graph)]
    rejected = subprocess.run(paired + ['--output', str(base_source)], text=True, capture_output=True)
    assert rejected.returncode != 0 and 'Review output must differ' in rejected.stderr
    assert base_source.read_text() == 'struct Historical {}'
    rejected = subprocess.run(paired + ['--changes', str(root / 'unused.json')], text=True, capture_output=True)
    assert rejected.returncode != 0 and 'Omit --changes' in rejected.stderr
    outputs = [active, alias]
    case_alias = active.with_name('POLICY.json')
    case_insensitive = case_alias.exists() and case_alias.samefile(active)
    if case_insensitive:
        outputs.append(case_alias)
    for output in outputs:
        rejected = subprocess.run(command + ['--repository', str(config), '--base', 'HEAD', '--mappings',
                                  str(candidate), '--output', str(output)], text=True, capture_output=True)
        assert rejected.returncode != 0 and 'Review output must differ' in rejected.stderr, rejected.stderr
        assert active.read_bytes() == proposed
    active.unlink()
    directory_alias = root / 'config-link'
    directory_alias.symlink_to(config, target_is_directory=True)
    for output in [active, active / 'report.json', case_alias, directory_alias / case_alias.name]:
        result = subprocess.run(command + ['--repository', str(config), '--base', 'HEAD', '--mappings',
                                str(candidate), '--output', str(output)], text=True, capture_output=True)
        conflicts = output == active or active in output.parents or case_insensitive
        assert ('Review output must differ' in result.stderr) == conflicts, (output, result.stderr)
        assert not active.exists()
    active.symlink_to('future/policy.json')
    for name, conflicts in [('policy.json', True), ('POLICY.json', case_insensitive), ('report.json', False)]:
        output = config / 'future' / name
        result = subprocess.run(command + ['--repository', str(config), '--base', 'HEAD', '--mappings',
                                str(candidate), '--output', str(output)], text=True, capture_output=True)
        assert ('Review output must differ' in result.stderr) == conflicts, (output, result.stderr)
        assert active.is_symlink() and not active.exists()
print('PASS: mapping review finds stale entries and source failures, validates repairs, and preserves inputs')
