"""Explicit, backed-up board Flash release; only exact occupied image sectors.

Never erases a whole slot, and never touches the unknown GBA slot tail.
Requires the read-only double-read backup made by board_gba_backup.py.
"""
import argparse
import hashlib
import json
from pathlib import Path
import sys
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
import k9game as k


def read_flash(board,address,size):
    data=bytearray()
    for offset in range(0,size,512):
        count=min(512,size-offset)
        result,raw=board.request(k.CMD_FL_READ,address+offset,count,timeout=1)
        if result or len(raw)!=count+4:raise RuntimeError('Flash read failed')
        data.extend(raw[4:])
    return bytes(data)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('slot',choices=['nes','gb','gba'])
    args=parser.parse_args()
    base=ROOT/'build/gba/native_backup'
    manifest=json.loads((base/'manifest.json').read_text())
    saved=next(item for item in manifest['flash'] if item['slot']==args.slot)
    original=(base/f'{args.slot}_slot_before.bin').read_bytes()
    if hashlib.sha256(original).hexdigest()!=saved['sha256']:raise RuntimeError('Local backup hash mismatch')
    source={'nes':'build/k9nes.bin','gb':'build/gb/k9gb.bin','gba':'build/gba/k9gba.bin'}[args.slot]
    path=ROOT/source;data=path.read_bytes();erased=(len(data)+65535)//65536*65536
    if not data or erased>0x280000 or b'\xaa\x99\x55\x66' not in data[:512]:
        raise RuntimeError('Unexpected image size/sync or unknown slot-tail overlap')
    if args.slot=='gba':
        from subprocess import run
        run([sys.executable,'-E',str(ROOT/'scripts/gba_build_manifest.py'),'--check'],check=True)
        # The seal covers the bitstream, not a stale prior .bin export.
        # write_cfgmem adds a preamble; everything after configuration sync
        # must still match the sealed .bit payload byte-for-byte.
        bit=(ROOT/'build/gba/k9gba.bit').read_bytes()
        sync=b'\xaa\x99\x55\x66';bit_sync=bit.find(sync);bin_sync=data.find(sync)
        if bit_sync<0 or bin_sync<0 or data[bin_sync:bin_sync+len(bit)-bit_sync]!=bit[bit_sync:]:
            raise RuntimeError('Flash export does not match sealed GBA bitstream; export again')
    board=k.K9Game()
    try:
        status=board.status()
        if not status.menu_on:raise RuntimeError('Open menu and finish all save writes before release')
        result,jedec=board.request(k.CMD_FL_ID)
        if result or jedec.hex()!=manifest['flash_id']:raise RuntimeError('Different Flash device')
        current=read_flash(board,saved['address'],0x400000)
        if current[:len(data)]==data:
            print('FLASH_ALREADY_IDENTICAL',args.slot);return
        if current!=original:raise RuntimeError('Current slot differs from verified backup; refusing erase')
        print('FLASH_SAFE_RELEASE_BEGIN',args.slot,'image',len(data),'erase',erased,flush=True)
        k.cmd_flash_write(board,SimpleNamespace(file=str(path),slot=args.slot,force=True))
        after=read_flash(board,saved['address'],0x400000)
        if after[:len(data)]!=data or after[erased:]!=original[erased:]:
            raise RuntimeError('Image or protected slot tail mismatch')
        record=dict(slot=args.slot,image_bytes=len(data),erased_bytes=erased,
                    sha256=hashlib.sha256(data).hexdigest(),protected_tail_identical=True)
        out=ROOT/'build/gba/native_acceptance';out.mkdir(exist_ok=True)
        (out/f'flash_{args.slot}.json').write_text(json.dumps(record,indent=2)+'\n')
        print('FLASH_SAFE_RELEASE_PASS',json.dumps(record),flush=True)
    finally:board.close()


if __name__=='__main__':main()
