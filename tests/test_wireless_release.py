"""Offline release-log safety checks; no FPGA or ESP32 access."""
from pathlib import Path
import runpy
import unittest

release = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'scripts/prepare_wireless_release.py'))
timing = release['timing']


class ReleaseTests(unittest.TestCase):
    def test_separate_nes_timing_lines(self):
        log = 'K9NES_SETUP_WNS=0.123' + chr(10) + 'K9NES_HOLD_WNS=0.021' + chr(10) + 'K9NES_BUILD_PASS'
        self.assertEqual(timing(log, 'K9NES'), dict(setup_ns=.123, hold_ns=.021))

    def test_gba_same_line_timing(self):
        log = 'K9GBA_SETUP_WNS=0.492 K9GBA_HOLD_WNS=0.021' + chr(10) + 'K9GBA_BUILD_PASS'
        self.assertEqual(timing(log, 'K9GBA'), dict(setup_ns=.492, hold_ns=.021))

    def test_negative_slack_rejected(self):
        log = 'K9GB_SETUP_WNS=-0.001 K9GB_HOLD_WNS=0.020' + chr(10) + 'K9GB_BUILD_PASS'
        with self.assertRaisesRegex(ValueError, 'SETUP'):
            timing(log, 'K9GB')

    def test_missing_completion_rejected(self):
        with self.assertRaisesRegex(ValueError, 'did not finish'):
            timing('K9GBA_SETUP_WNS=1 K9GBA_HOLD_WNS=1', 'K9GBA')

    def test_critical_warning_rejected(self):
        log = 'CRITICAL WARNING: example' + chr(10) + 'K9GBA_BUILD_PASS'
        with self.assertRaisesRegex(ValueError, 'critical warnings'):
            timing(log, 'K9GBA')

    def test_missing_hold_rejected(self):
        log = 'K9GBA_SETUP_WNS=1' + chr(10) + 'K9GBA_BUILD_PASS'
        with self.assertRaisesRegex(ValueError, 'HOLD'):
            timing(log, 'K9GBA')

    def test_only_exact_known_gb_diagnostics_accepted(self):
        lines = [f"CRITICAL WARNING: [Synth 8-5799] Converted tricell instance 'instance{i}' to logic" for i in range(125)]
        lines += [f"CRITICAL WARNING: [Project 1-486] Could not resolve non-primitive black box cell '{cell}' instantiated as '{inst}' [E:/rtl/gb/k9gb_top.sv:151]" for cell, inst in [('gb', 'gb'), ('cart_top', 'cart')]]
        log = chr(10).join(lines)
        self.assertEqual(release['known_gb_diagnostics'](log)['tricell_conversions'], 125)
        with self.assertRaisesRegex(ValueError, 'unexpected'):
            release['known_gb_diagnostics'](log + chr(10) + 'CRITICAL WARNING: [New 1-1] unexpected issue')

    def test_partial_legacy_warning_set_rejected(self):
        with self.assertRaisesRegex(ValueError, 'unexpected'):
            release['known_gb_diagnostics']("CRITICAL WARNING: [Synth 8-5799] Converted tricell instance 'x' to logic")


if __name__ == '__main__':
    unittest.main()
