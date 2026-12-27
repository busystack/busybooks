import unittest

from tools.check_analysis import KNOWN, unexpected


class AnalysisGateTest(unittest.TestCase):
    def test_only_known_sdk_deprecations_are_allowed(self):
        def warning(name):
            return f"INFO|HINT|DEPRECATED_MEMBER_USE|lib/app.dart|1|1|2|'{name}' is deprecated."

        name = "package:flutter/material.dart"
        existing = [warning(name)] * KNOWN[name]
        new = [
            warning(name),
            warning("someOldMethod"),
            "INFO|LINT|SOME_LINT|lib/app.dart|1|1|2|New lint",
            "WARNING|STATIC_WARNING|UNUSED_IMPORT|lib/app.dart|1|1|2|Unused import",
            "Unexpected analyzer output",
        ]
        self.assertEqual(list(unexpected(existing + new)), new)
