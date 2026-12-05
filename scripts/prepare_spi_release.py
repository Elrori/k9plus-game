"""Package audited SPI images and ESP firmware; no hardware access."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
import firmware
from prepare_wireless_release import known_gb_diagnostics

def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()

def reviewed_diagnostics(core, log):
    lines = [line for line in log.splitlines() if line.startswith('CRITICAL WARNING:')]
    if core == 'gb':
        return known_gb_diagnostics(log)
    # The first NES build omitted -from on this constraint. The routed audit
    # re-applied the real MISO register path and re-exported the deployed image.
    if core == 'nes' and len(lines) == 1 and lines[0].startswith(
            'CRITICAL WARNING: [Constraints 18-540] set_max_delay -datapath_only requires -from to be non-empty.'):
        return {'initial_constraint_corrected_by_final_spi_audit': True}
    if lines:
        raise ValueError(f'{core}: unexpected critical diagnostics')
    return {}


def compiled_build_id(core, log):
    if core == 'gba':
        ids = set(re.findall(r'Parameter PERF_BUILD_ID bound to: ([0-9]+)', log))
        if len(ids) != 1:
            raise ValueError('Missing/ambiguous synthesized GBA build ID')
        return f'{int(ids.pop()):08x}'
    match = re.search(r'^K9'+core.upper()+r'_BUILD_ID=([0-9a-f]{8})$', log, re.M)
    if not match:
        raise ValueError('Missing synthesized build ID')
    return match[1]


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--source',type=Path,required=True,help='Build directory containing nes/gb/gba and per-core build logs')
    p.add_argument('--name',required=True)
    p.add_argument('--activate',action='store_true')
    p.add_argument('--gateway-evidence',type=Path,
                   help='New ESP acceptance directory when reusing audited FPGA builds')
    a=p.parse_args()
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]{0,79}',a.name):p.error('Use a simple release name')
    source=a.source.resolve();out=ROOT/'build/releases'/a.name
    if out.exists():raise ValueError('Release already exists; use a new name')
    manifest=dict(name='K9 SPI gateway '+a.name,board='K9+ XC7A50T-FGG484 + XI050CD',flash_jedec='c22018',images=[])
    acceptance=dict(cores={},esp32_files={},hardware_tested=False,physical_ble_pair_tested=False)
    for core,stem in [('nes','k9nes'),('gb','k9gb'),('gba','k9gba')]:
        d=source/core
        if core=='nes' and not d.exists():d=source
        check=d/'spi_acceptance.json';audit=json.loads(check.read_text())
        if audit['top']!=stem or audit['blackboxes'] or min(audit['setup_ns'],audit['hold_ns'])<0:raise ValueError('Invalid routed audit')
        if check.stat().st_mtime<(d/'routed.dcp').stat().st_mtime:raise ValueError('Stale routed audit')
        logs=[source/(core+'_console.log'),source/('vivado_build_'+core+'.log'),d/'vivado.log']
        logpath=next((path for path in logs if path.is_file()),None)
        if logpath is None:raise ValueError(f'{core}: build log missing')
        log=logpath.read_text(errors='replace')
        diagnostics=reviewed_diagnostics(core,log)
        if audit.get('mailbox_ramb18')!=2 or audit.get('mmcm')!=2:raise ValueError('Invalid SPI resource audit')
        if audit.get('pins')!={'sck':'N4','mosi':'P4','miso':'M6','cs':'L5','ready':'L3'}:raise ValueError('Invalid pin audit')
        if not re.search(r'^K9'+core.upper()+r'_BUILD_PASS$',log,re.M):raise ValueError('Incomplete build')
        if re.search(r'^ERROR:',log,re.M):raise ValueError('Build errors')
        build=compiled_build_id(core,log)
        target=out/core;target.mkdir(parents=True)
        item=dict(slot=core,address=firmware.k.SLOTS[core],build=build)
        for ext in ['bit','bin']:
            path=d/(stem+'.'+ext)
            if path.stat().st_mtime<(d/'routed.dcp').stat().st_mtime:raise ValueError('Stale bit/bin')
            dest=target/path.name;shutil.copy2(path,dest)
            item[ext]=dest.relative_to(ROOT).as_posix();item[ext+'_sha256']=sha(dest)
        for name in ['spi_acceptance.json','timing_route.rpt','utilization_route.rpt','spi_output_timing.rpt','route_status.rpt','drc_final.rpt']:
            shutil.copy2(d/name,target/name)
        shutil.copy2(logpath,target/'build.log')
        final_log=source/(core+'_final_console.log')
        if final_log.exists():shutil.copy2(final_log,target/'final_export.log')
        audit_log=source/(core+'_audit_console.log')
        if audit_log.exists():shutil.copy2(audit_log,target/'final_audit.log')
        audit['reviewed_diagnostics']=diagnostics
        manifest['images'].append(item);acceptance['cores'][core]=audit
    esp=ROOT/'build/esp32_pad';flash=json.loads((esp/'flasher_args.json').read_text())
    if flash['extra_esptool_args']['chip']!='esp32c3':raise ValueError('Wrong ESP target')
    for name in ['flash_args','flasher_args.json',*flash['flash_files'].values()]:
        src=(esp/name).resolve()
        if not src.is_relative_to(esp.resolve()):raise ValueError('ESP path escape')
        dest=out/'esp32c3'/name;dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(src,dest)
        acceptance['esp32_files'][name]=sha(dest)
    source_files=list((ROOT/'rtl').rglob('*.sv'))+list((ROOT/'firmware/esp32_pad').rglob('*'))
    source_files += [ROOT/'constraints/k9nes.xdc',ROOT/'host/k9serial.py',ROOT/'host/k9game.py']
    acceptance['source_sha256']={p.relative_to(ROOT).as_posix():sha(p) for p in source_files if p.is_file()}
    for name in ['docs/SPI_GATEWAY.md','docs/WIRELESS_PAD.md','docs/SPI_GATEWAY_20261205.md','docs/USB_SPEED_20261205.md']:
        if (ROOT/name).is_file():shutil.copy2(ROOT/name,out/Path(name).name)
    for label,d in [('Bluepad32',ROOT/'build/deps/bluepad32'),('BTstack',ROOT/'build/deps/bluepad32/external/btstack')]:
        for license in d.glob('LICENSE*'):
            if license.is_file():
                dest=out/'licenses'/(label+'_'+license.name);dest.parent.mkdir(exist_ok=True);shutil.copy2(license,dest)
    # Preserve measured evidence without treating it as full physical acceptance.
    evidence_names=['flash_deploy/report.json','wifi_acceptance.json',
                    'sd_usb_pipelined.json','gba_usb_acceptance.json',
                    'final_hardware_acceptance.json','gba_warm_profile.json',
                    'gui_smoke.log','host_tests_final.log','spi_sim_final.log',
                    'mapping_final.log','pad_tests.log','shell_tests.log',
                    'esp_build8.log','esp_flash8.log','usb_rom_load.log']
    acceptance['evidence']={}
    for name in evidence_names:
        evidence=source/name
        if not evidence.is_file():continue
        dest=out/'evidence'/name;dest.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(evidence,dest);acceptance['evidence'][name]=sha(dest)
    deployment=source/'flash_deploy/report.json'
    if deployment.is_file():
        data=json.loads(deployment.read_text())
        acceptance['flash_deployment_matches']=bool(data.get('completed')) and all(
            any(s['slot']==image['slot'] and s['image_sha256']==image['bin_sha256']
                for s in data['slots']) for image in manifest['images'])
    final_test=source/'final_hardware_acceptance.json'
    acceptance['hardware_tested']=acceptance.get('flash_deployment_matches',False) and final_test.is_file() and bool(json.loads(final_test.read_text()).get('passed'))
    if a.gateway_evidence:
        gateway_dir=a.gateway_evidence.resolve()
        gateway_test=json.loads((gateway_dir/'final_acceptance.json').read_text())
        if gateway_test.get('app_sha256')!=sha(esp/'k9_wireless_pad.bin') or not gateway_test.get('passed'):
            raise ValueError('Gateway hardware evidence does not match the packaged ESP app')
        for src in gateway_dir.iterdir():
            if src.is_file() and src.suffix in ('.json','.log','.py'):
                dest=out/'evidence'/'usb_speed'/src.name
                dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(src,dest)
                acceptance['evidence']['usb_speed/'+src.name]=sha(dest)
        acceptance['inherited_fpga_hardware_tested']=acceptance['hardware_tested']
        acceptance['gateway_hardware_tested']=True
        acceptance['hardware_tested']=acceptance['inherited_fpga_hardware_tested'] and gateway_test['passed']
    acceptance['phone_tested']=False
    acceptance['full_acceptance']=False
    acceptance['note']='Hardware-tested scope is recorded in evidence; phone and two physical BLE controllers require separate acceptance.'
    (out/'firmware_release.json').write_text(json.dumps(manifest,indent=2)+'\n')
    (out/'acceptance.json').write_text(json.dumps(acceptance,indent=2)+'\n')
    firmware.load_release(out/'firmware_release.json', root=ROOT)
    if a.activate:
        shutil.copy2(firmware.MANIFEST,out/'previous_firmware_release.json')
        temporary=firmware.MANIFEST.with_suffix('.json.tmp')
        with temporary.open('x',encoding='utf-8',newline='\n') as stream:
            stream.write(json.dumps(manifest,indent=2)+'\n')
        temporary.replace(firmware.MANIFEST)
    print('K9_SPI_RELEASE_READY',out)

if __name__=='__main__':main()
