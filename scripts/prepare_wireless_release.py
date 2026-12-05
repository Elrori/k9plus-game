"""Package completed offline builds; no network, JTAG, Flash or SD access."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import firmware

CORES = {
    'nes': ('build', 'k9nes', 'build/vivado_build_nes.log', 'K9NES'),
    'gb': ('build/gb', 'k9gb', 'build/vivado_build_gb.log', 'K9GB'),
    'gba': ('build/gba', 'k9gba', 'build/gba/vivado.log', 'K9GBA'),
}


def known_gb_diagnostics(log):
    # Same staged-OOC diagnostics as the pre-wireless accepted GB build.
    # No severity suppression: retain original log and require a fully linked
    # routed checkpoint with zero black boxes in check_wireless_routed.tcl.
    lines = [line for line in log.splitlines() if line.startswith('CRITICAL WARNING:')]
    tricells = [line for line in lines if re.fullmatch(
        re.escape('CRITICAL WARNING: [Synth 8-5799] Converted tricell instance ') + r"'[^']+' to logic", line)]
    placeholders = [line for line in lines if re.fullmatch(
        re.escape('CRITICAL WARNING: [Project 1-486] Could not resolve non-primitive black box cell ') +
        r"'(?:gb|cart_top)' instantiated as '(?:gb|cart)' " + re.escape('[') + r'.*k9gb_top[.]sv:[0-9]+' + re.escape(']'), line)]
    if lines and (len(tricells) != 125 or len(placeholders) != 2 or len(lines) != 127):
        raise ValueError('GB: unexpected critical diagnostics; inspect full build log')
    return dict(tricell_conversions=len(tricells), staged_ooc_placeholders=len(placeholders))


def timing(log, prefix):
    if not re.search(r'^' + prefix + r'_BUILD_PASS$', log, re.M):
        raise ValueError(f'{prefix}: full build did not finish')
    if re.search(r'^ERROR:', log, re.M):
        raise ValueError(f'{prefix}: errors/critical warnings in build log')
    if prefix == 'K9GB':
        known_gb_diagnostics(log)
    elif re.search(r'^CRITICAL WARNING:', log, re.M):
        raise ValueError(f'{prefix}: errors/critical warnings in build log')
    result = {}
    for kind in ('SETUP', 'HOLD'):
        match = re.search(prefix + '_' + kind + r'_WNS=(-?[0-9]+(?:[.][0-9]+)?)', log)
        if not match or float(match[1]) < 0:
            raise ValueError(f'{prefix}: {kind} timing not closed')
        result[kind.lower() + '_ns'] = float(match[1])
    return result


def main():
    # Preserve historical diagnostics helpers for old reports/tests. New releases
    # always go through the SPI packager and its routed-mailbox checks.
    subprocess.run([sys.executable, '-E', str(ROOT / 'scripts/prepare_spi_release.py'),
                    '--source', str(ROOT / 'build'), *sys.argv[1:]], check=True)


if __name__ == '__main__':
    main()
