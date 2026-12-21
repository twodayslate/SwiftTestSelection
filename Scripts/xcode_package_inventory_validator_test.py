#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Zachary Gorak
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""Regression checks for the package fixture's selection-to-execution boundary."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import xcode_package_inventory_test as fixture


class PackageInventoryValidatorTests(unittest.TestCase):
    def reject_selection(self, selected):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            (work / 'capture.json').write_text(json.dumps({'selectedTests': selected, 'diagnostics': []}))
            with patch.object(fixture, 'run', side_effect=AssertionError('Must reject before tool execution')) as run:
                with self.assertRaises(AssertionError):
                    fixture.validate(Path('/unused/tool'), [], work, work, 'revision', work / 'result.json', 'destination')
                run.assert_not_called()

    def test_rejects_empty_selection_before_execution(self):
        self.reject_selection([])

    def test_rejects_unexpected_selection_before_execution(self):
        for selected in [None, ['UnitTests/other()'], ['UnitTests/packageValue()', 'UnitTests/other()'],
                         ['UnitTests/packageValue()', 'UnitTests/packageValue()']]:
            with self.subTest(selected=selected):
                self.reject_selection(selected)


if __name__ == '__main__':
    unittest.main()
