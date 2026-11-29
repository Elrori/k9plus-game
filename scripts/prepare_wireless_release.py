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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--name', required=True, help='Unique release folder name')
    parser.add_argument('--activate', action='store_true', help='Select package in game center; does not flash hardware')
    args = parser.parse_args()
    if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}', args.name):
        parser.error('Use a simple unique folder name')
    out = ROOT / 'build/releases' / args.name
    if out.exists():
        raise SystemExit('Release already exists; refusing to overwrite')
    subprocess.run([sys.executable, '-E', str(ROOT / 'scripts/gba_build_manifest.py'), '--check'], check=True)
    records = {}
    for core, (folder, stem, logname, prefix) in CORES.items():
        directory = ROOT / folder
        log = (ROOT / logname).read_text(errors='replace')
        report = timing(log, prefix)
        accepted = ROOT / 'build/wireless_acceptance' / (core + '.json')
        routed = directory / 'routed.dcp'
        uart = json.loads(accepted.read_text())
        if accepted.stat().st_mtime < routed.stat().st_mtime:
            raise ValueError(f'{core}: routed UART checks are stale')
        expected = dict(core=core, uart_pin='N4', uart_io='LVCMOS33', uart_pullup=True, synchronizer_stages=2, black_boxes=0)
        if any(uart.get(key) != value for key, value in expected.items()):
            raise ValueError(f'{core}: routed UART acceptance missing or incorrect')
        if any(uart.get(key) != value for key, value in report.items()):
            raise ValueError(f'{core}: routed timing differs from build log')
        if core == 'gba':
            source = (ROOT / 'rtl/gba/k9gba_top.sv').read_text()
            build = re.search(r"BUILD_ID[(]32'h([0-9a-fA-F]{8})[)]", source)[1]
        else:
            build = re.search(prefix + r'_BUILD_ID=([0-9a-fA-F]{8})', log)[1]
        for ext in ('bit', 'bin'):
            path = directory / (stem + '.' + ext)
            if path.stat().st_mtime < routed.stat().st_mtime:
                raise ValueError(f'{core}: stale {ext} export')
        records[core] = dict(report, build=build, directory=directory, stem=stem)
    esp = ROOT / 'build/esp32_pad'
    flash = json.loads((esp / 'flasher_args.json').read_text())
    if flash['extra_esptool_args']['chip'] != 'esp32c3':
        raise ValueError('ESP image targets the wrong chip')
    esp_files = ['flash_args', 'flasher_args.json', *flash['flash_files'].values()]
    for name in esp_files:
        path = (esp / name).resolve()
        if not path.is_relative_to(esp.resolve()) or not path.is_file():
            raise ValueError('ESP flash manifest contains an invalid path')
    out.mkdir(parents=True, exist_ok=False)
    shutil.copy2(ROOT / 'docs/WIRELESS_PAD.md', out / 'WIRELESS_PAD.md')
    notices = out / 'licenses'
    notices.mkdir()
    for label, folder in (('Bluepad32', ROOT / 'build/deps/bluepad32'),
                          ('BTstack', ROOT / 'build/deps/bluepad32/external/btstack')):
        for license_file in folder.glob('LICENSE*'):
            if license_file.is_file():
                shutil.copy2(license_file, notices / (label + '_' + license_file.name))
    manifest = dict(name='K9+ wireless pad ' + args.name, board='K9+ XC7A50T-FGG484 + XI050CD',
                    flash_jedec='c22018', images=[])
    acceptance = dict(created_local=datetime.now().astimezone().isoformat(), hardware_tested=False,
                      note='Offline build/route tests only; not flashed or BLE-tested', cores={}, esp32_files={})
    for core, record in records.items():
        target = out / core
        target.mkdir()
        item = dict(slot=core, address=firmware.k.SLOTS[core], build=record['build'])
        for ext in ('bit', 'bin'):
            dest = target / (record['stem'] + '.' + ext)
            shutil.copy2(record['directory'] / dest.name, dest)
            item[ext] = dest.relative_to(ROOT).as_posix()
            item[ext + '_sha256'] = firmware.sha(dest.read_bytes())
        for name in ('timing_route.rpt', 'utilization_route.rpt', 'drc_route.rpt'):
            shutil.copy2(record['directory'] / name, target / name)
        _, _, logname, _ = CORES[core]
        shutil.copy2(ROOT / logname, target / 'vivado.log')
        shutil.copy2(ROOT / 'build/wireless_acceptance' / (core + '.json'), target / 'uart_acceptance.json')
        manifest['images'].append(item)
        acceptance['cores'][core] = {key: record[key] for key in ('build', 'setup_ns', 'hold_ns')}
        if core == 'gb':
            acceptance['cores'][core]['reviewed_legacy_diagnostics'] = known_gb_diagnostics((ROOT / logname).read_text(errors='replace'))
    shutil.copy2(ROOT / 'build/gba/accepted_build.json', out / 'gba/accepted_build.json')
    for name in esp_files:
        dest = out / 'esp32c3' / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(esp / name, dest)
        acceptance['esp32_files'][name] = firmware.sha(dest.read_bytes())
    release_json = out / 'firmware_release.json'
    release_json.write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    firmware.load_release(release_json)
    (out / 'acceptance.json').write_text(json.dumps(acceptance, indent=2) + '\n', encoding='utf-8')
    if args.activate:
        previous = ROOT / 'host/firmware_release.json'
        shutil.copy2(previous, out / 'previous_firmware_release.json')
        temporary = previous.with_suffix('.json.tmp')
        if temporary.exists():
            raise ValueError('Manifest temporary file exists; left unchanged')
        with temporary.open('x', encoding='utf-8') as stream:
            stream.write(release_json.read_text(encoding='utf-8'))
        temporary.replace(previous)
        firmware.load_release()
    print('K9_WIRELESS_RELEASE_READY', out, 'game_center_selected=' + str(args.activate))


if __name__ == '__main__':
    main()
