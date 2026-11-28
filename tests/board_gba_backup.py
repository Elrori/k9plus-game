"""Read-only SD metadata/file backup and three Flash-slot double read.

Run on a known NES/GB menu before any new GBA save firmware is configured.
No SD writes, Flash writes, reset, or selection commands are sent.
"""
from pathlib import Path
import argparse
import hashlib
import json
import struct
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/'host'))
import k9game as k
import fat32

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resume', action='store_true', help='Reuse completed local file/metadata backups after a Flash-read retry')
    args=parser.parse_args()
    out = ROOT/'build/gba/native_backup'
    out.mkdir(parents=True, exist_ok=True)
    board = k.K9Game()
    try:
        status = board.status()
        if not status.menu_on:
            raise RuntimeError('Stop at the existing menu before read-only backup')
        result, raw_id = board.request(k.CMD_FL_ID)
        if result or raw_id != bytes.fromhex('001820c2'):
            raise RuntimeError(f'Unexpected Flash ID: {raw_id.hex()}')
        volume, directory = k.native_volume(board)
        metadata = {0, *range(volume.part_lba, volume.part_lba+volume.reserved)}
        # All FAT sectors: preserve mirrored allocation state, not only a hint.
        metadata.update(range(volume.fat_lba, volume.data_lba))
        protected = set()
        records = []
        files = out/'files'
        files.mkdir(exist_ok=True)
        def walk(first, prefix=''):
            for cluster in volume.chain(first):
                metadata.update(range(volume.cluster_lba(cluster), volume.cluster_lba(cluster)+volume.spc))
            for entry in volume.entries(first):
                if entry.name in ('.', '..'):
                    continue
                relative = prefix+entry.name
                if entry.is_dir:
                    walk(entry.cluster, relative+'/')
                elif entry.cluster:
                    sectors = [volume.cluster_lba(c)+s for c in volume.chain(entry.cluster) for s in range(volume.spc)]
                    protected.update(sectors)
                    target = files/relative
                    target.parent.mkdir(parents=True, exist_ok=True)
                    digest = hashlib.sha256()
                    left = entry.size
                    if args.resume and target.exists() and target.stat().st_size == entry.size:
                        digest.update(target.read_bytes());left=0
                    else:
                        with target.open('wb') as stream:
                            for lba in sectors:
                                if not left:
                                    break
                                data = board.sd_read(lba)[:left]
                                stream.write(data); digest.update(data); left -= len(data)
                    if left:
                        raise RuntimeError('Truncated file backup')
                    records.append(dict(path=relative, size=entry.size, sha256=digest.hexdigest(), sectors=sectors))
                    print('BACKED_UP_FILE', relative, entry.size, flush=True)
        walk(volume.root_cluster)
        metadata_path=out/'sd_metadata.before.bin'
        if not (args.resume and metadata_path.exists() and metadata_path.stat().st_size == len(metadata)*516):
            with metadata_path.open('wb') as stream:
                for index, lba in enumerate(sorted(metadata)):
                    stream.write(struct.pack('<I',lba)+board.sd_read(lba))
                    if index%4096 == 0:
                        print('BACKUP_METADATA',index,len(metadata),flush=True)
        flash = []
        for name, address in k.SLOTS.items():
            # Slot size4MiB; complete range, read twice before any erase.
            target = out/f'{name}_slot_before.bin'
            digest = hashlib.sha256()
            with target.open('wb') as stream:
                for offset in range(0,0x400000,512):
                    result,data=board.request(k.CMD_FL_READ,address+offset,512)
                    # Prefix is flash status/JEDEC info, not an address echo.
                    if result or len(data)!=516:
                        raise RuntimeError('Flash backup short read')
                    data=data[4:]
                    stream.write(data);digest.update(data)
            expected=target.read_bytes()
            for offset in range(0,len(expected),512):
                result,data=board.request(k.CMD_FL_READ,address+offset,512)
                if result or len(data)!=516 or data[4:]!=expected[offset:offset+512]:
                    raise RuntimeError('Flash backup double-read mismatch')
            flash.append(dict(slot=name,address=address,size=len(expected),sha256=digest.hexdigest(),
                              erased=all(byte==255 for byte in expected)))
            print('BACKUP_FLASH_DOUBLE_READ_PASS',flash[-1],flush=True)
        manifest=dict(build=f'{status.build_id:08x}',flash_id=raw_id.hex(),part_lba=volume.part_lba,
                      total=volume.total,spc=volume.spc,fat_lba=volume.fat_lba,fat_size=volume.fat_size,
                      data_lba=volume.data_lba,metadata_sectors=len(metadata),
                      protected_sectors=len(protected),files=records,flash=flash)
        (out/'manifest.json').write_text(json.dumps(manifest,indent=2,ensure_ascii=False),encoding='utf-8')
        print('GBA_READ_ONLY_BACKUP_PASS',flush=True)
    finally:
        board.close()

if __name__=='__main__':
    main()
