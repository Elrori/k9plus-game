"""Seal/check a completed volatile GBA build before JTAG configuration."""
import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'build/gba'
def digest(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def inputs():
    paths=list((OUT/'frozen').glob('*'))
    paths=[p for p in paths if p.suffix in ('.v','.sv','.hex','.json','.tcl')]
    paths+=list((ROOT/'rtl/gba').glob('*.sv'))
    paths += [ROOT/'rtl'/n for n in ('k9_clocks.sv','k9_rgmii_rx_phy.sv','rgmii_tx.sv','k9_axis_register.sv','k9_eth.sv','sd_spi.sv','spi_flash.sv','k9_uart_pad.sv','k9_system.sv','menu_text.mem','font8x8.mem')]
    paths += [ROOT/'constraints/k9nes.xdc',ROOT/'scripts/build_gba.tcl',ROOT/'scripts/implement_gba.tcl']
    paths += list((ROOT/'third_party/nestang/src/hdmi2').glob('*.sv'))
    paths += [ROOT/'third_party/verilog-ethernet'/n for n in ('lfsr.v','axis_gmii_rx.v','axis_gmii_tx.v')]
    return sorted(set(paths))
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--check',action='store_true');a=p.parse_args()
    seal=OUT/'accepted_build.json';bit=OUT/'k9gba.bit'
    if a.check:
        record=json.loads(seal.read_text())
        for name,expected in record['sha256'].items():
            if digest(ROOT/name)!=expected:raise SystemExit(f'Build/source mismatch: {name}; rebuild and seal first')
        print('GBA_BUILD_MANIFEST_CHECK_PASS',record['setup_ns'],record['hold_ns']);return
    log=(OUT/'vivado.log').read_text(errors='replace')
    if not re.search(r'^K9GBA_BUILD_PASS$',log,re.M):raise SystemExit('Build has not completed successfully')
    if re.search(r'^(?:ERROR:|CRITICAL WARNING:)',log,re.M):raise SystemExit('Build has errors/critical warnings')
    if 'K9GBA_RAM_CHECK IWRAM=8 EEPROM=2' not in log:raise SystemExit('Missing full-capacity core RAM check')
    m=re.search(r'^K9GBA_SETUP_WNS=([-0-9.]+) K9GBA_HOLD_WNS=([-0-9.]+)',log,re.M)
    if not m or min(map(float,m.groups()))<0:raise SystemExit('Timing not closed')
    paths=inputs()
    if any(p.stat().st_mtime>bit.stat().st_mtime for p in paths):raise SystemExit('Source newer than bitstream')
    record=dict(setup_ns=float(m[1]),hold_ns=float(m[2]),
        sha256={p.relative_to(ROOT).as_posix():digest(p) for p in paths+[bit]})
    seal.write_text(json.dumps(record,indent=2)+'\n')
    print('GBA_BUILD_SEALED',record['setup_ns'],record['hold_ns'],digest(bit))
if __name__=='__main__':main()
