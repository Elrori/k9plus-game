"""Explicit additive FAT32 GBA test preparation; never raw/format/overwrite.
Temporarily boot the existing NES firmware before using this script.
Preserves every existing file's data sectors and journals each first write.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import zipfile

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
import fat32
import gba
import k9game as k

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('--name',required=True,help='New exact /rom filename; existing file never overwritten')
    args=parser.parse_args()
    data=args.source.read_bytes()
    if data[:4]==b'PK':
        with zipfile.ZipFile(args.source) as archive:
            candidates=[e for e in archive.infolist() if e.filename.lower().endswith('.gba') and not e.filename.startswith('__MACOSX/')]
            if len(candidates)!=1 or candidates[0].file_size>0x2000000:raise ValueError('Archive must contain exactly one <=32MiB GBA')
            data=archive.read(candidates[0])
    gba.validate_rom(data,0x2000000)
    if not args.name.lower().endswith('.gba'):raise ValueError('Destination must end in .gba')
    board=k.K9Game()
    out=ROOT/'build/gba/sd_prepare';out.mkdir(parents=True,exist_ok=True)
    journal_path=out/(args.name+'.before.bin')
    try:
        if board.request(k.CMD_PING)[1][12:16]==b'4GBA':raise RuntimeError('Use existing NES firmware for this explicit FAT write')
        board.send(k.CMD_MENU,1)
        volume,directory=k.native_volume(board,create=False)
        previous=volume.lookup(args.name,directory)
        if previous:
            if previous.is_dir or volume.read_entry(previous)!=data:raise RuntimeError('Destination already exists with different contents; will not replace')
            print('GBA_SD_EXISTING_IDENTICAL',args.name);return
        if journal_path.exists():raise RuntimeError('Previous journal exists; review before retrying')
        protected=set()
        def walk(first):
            for entry in volume.entries(first):
                if entry.name in ('.','..'):continue
                if entry.is_dir:walk(entry.cluster)
                elif entry.cluster:
                    protected.update(volume.cluster_lba(c)+s for c in volume.chain(entry.cluster) for s in range(volume.spc))
        walk(volume.root_cluster)
        mbr=board.sd_read(0);written=set()
        with journal_path.open('xb') as journal:
            def guarded(blocks,*unused,**kwargs):
                for lba,block in blocks:
                    if len(block)!=512 or lba==0 or not volume.part_lba<=lba<volume.part_lba+volume.total:
                        raise RuntimeError('Unsafe sector write rejected')
                    if lba in protected:raise RuntimeError('Write intersects pre-existing file data')
                    if lba not in written:
                        journal.write(struct.pack('<I',lba)+board.sd_read(lba));written.add(lba)
                journal.flush()
                board.sd_write_blocks(blocks,progress=k.progress_bar('write'))
            volume._write=guarded
            entry=volume.write_native(args.name,data,directory)
            actual=volume.read_entry(entry)
            if actual!=data:raise RuntimeError('Full file readback mismatch')
            if board.sd_read(0)!=mbr:raise RuntimeError('MBR changed')
        record=dict(name=args.name,bytes=len(data),sha256=hashlib.sha256(actual).hexdigest(),
                    writes=len(written),protected_sectors=len(protected),mbr_unchanged=True,
                    no_preexisting_file_data_overwritten=True)
        (out/(args.name+'.json')).write_text(json.dumps(record,indent=2))
        print('GBA_SD_PREPARE_PASS',json.dumps(record))
    finally:board.close()

if __name__=='__main__':main()
