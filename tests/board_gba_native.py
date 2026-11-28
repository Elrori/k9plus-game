"""Explicit board acceptance for the original K9 save/CPU diagnostic only.

preflight is read-only and journals the FAT-allocated space the FPGA will use.
exercise launches the named diagnostic, snapshots on ESC and verifies resume.
restore repeats after JTAG/Flash reconfiguration to verify actual persistence.
No raw SD writes, formatting, or Flash programming are performed here.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import time
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k

OUT = ROOT / 'build/gba/native_acceptance'
NAME = 'K9 Save CPU Diagnostic.gba'


def write_json(name, value):
    (OUT / name).write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8')


def deny_write(*args, **kwargs):
    raise RuntimeError('This acceptance test never writes raw SD sectors')


def preflight(board):
    import fat32
    if not board.status().menu_on:
        raise RuntimeError('Use the known existing menu before preflight')
    volume = fat32.Fat32(board.sd_read, deny_write)
    directory = volume.lookup('rom')
    if not directory or not directory.is_dir:
        raise RuntimeError('Existing /rom directory required for this test')
    entry = volume.lookup(NAME, directory.cluster)
    expected = (ROOT / 'build/gba/persistence_demo/save.gba').read_bytes()
    if not entry or volume.read_entry(entry) != expected:
        raise RuntimeError('Original test diagnostic missing or different')
    checksum = zlib.crc32(expected)
    save_name = f'{checksum:08X}.SAV'
    if volume.lookup(save_name, directory.cluster):
        raise RuntimeError('Diagnostic save already exists; do not overwrite preflight evidence')
    protected = set()
    def walk(first):
        for cluster in volume.chain(first):
            protected.update(range(volume.cluster_lba(cluster), volume.cluster_lba(cluster) + volume.spc))
        for item in volume.entries(first):
            if item.name in ('.', '..'):
                continue
            if item.is_dir:
                walk(item.cluster)
            elif item.cluster:
                for cluster in volume.chain(item.cluster):
                    protected.update(range(volume.cluster_lba(cluster), volume.cluster_lba(cluster) + volume.spc))
    walk(volume.root_cluster)
    needed = (514 + volume.spc - 1) // volume.spc
    count = 0
    for cluster in range(2, volume.clusters + 2):
        count = count + 1 if volume.get(cluster) == 0 else 0
        if count == needed:
            start = cluster - needed + 1
            break
    else:
        raise RuntimeError('No contiguous free allocation available')
    first = volume.cluster_lba(start)
    sectors = set(range(first, first + needed * volume.spc))
    if sectors & protected:
        raise RuntimeError('Predicted allocation overlaps an existing file/directory')
    metadata = {0}
    for cluster in range(start, start + needed):
        metadata.update(volume.fat_lba + copy * volume.fat_size + cluster // 128
                        for copy in range(volume.nfats))
    for cluster in volume.chain(directory.cluster):
        metadata.update(range(volume.cluster_lba(cluster), volume.cluster_lba(cluster) + volume.spc))
    journal = OUT / 'save_space.before.bin'
    with journal.open('xb') as stream:
        for lba in sorted(sectors | metadata):
            stream.write(struct.pack('<I', lba) + board.sd_read(lba))
    record = dict(name=NAME, save_name=save_name, rom_crc=f'{checksum:08X}',
                  rom_sha256=hashlib.sha256(expected).hexdigest(), cluster=start,
                  clusters=needed, spc=volume.spc, file_lba=first,
                  data_sectors=sorted(sectors), metadata_sectors=sorted(metadata),
                  part_lba=volume.part_lba, total=volume.total,
                  mbr_sha256=hashlib.sha256(board.sd_read(0)).hexdigest())
    write_json('preflight.json', record)
    print('GBA_SAVE_PREFLIGHT_PASS', json.dumps(record | {'data_sectors': len(sectors), 'metadata_sectors': len(metadata)}), flush=True)


def wait_saved(board, timeout=90):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        state = gba.info(board)
        if state['save_error'] or state['fault']:
            raise RuntimeError(f'Save/runtime failure: {state}')
        if state['paused'] and not state['dirty'] and not state['save_active']:
            return state
        time.sleep(.1)
    raise RuntimeError('Timed out waiting for verified save')


def mailbox(board):
    data = gba.read_mem(board, 0x7c0000, 16)
    if data[:4] != b'K9SV':
        raise RuntimeError(f'Diagnostic not executing: {data.hex()}')
    return dict(hex=data.hex(), boots=data[4], presses=data[5],
                loops=int.from_bytes(data[8:11], 'little'),
                frames=int.from_bytes(data[12:14], 'little'))


def inspect_save(board, record):
    import fat32
    volume = fat32.Fat32(board.sd_read, deny_write)
    directory = volume.lookup('rom').cluster
    entry = volume.lookup(record['save_name'], directory)
    if not entry or entry.size != 263168 or entry.cluster != record['cluster']:
        raise RuntimeError('Save allocation differs from guarded preflight')
    chain = volume.chain(entry.cluster)
    if chain != list(range(record['cluster'], record['cluster'] + record['clusters'])):
        raise RuntimeError('Save cluster chain differs from guarded contiguous allocation')
    for cluster in chain:
        offset = (cluster % 128) * 4
        values = [struct.unpack_from('<I', board.sd_read(volume.fat_lba + copy * volume.fat_size + cluster // 128), offset)[0]
                  for copy in range(volume.nfats)]
        if len(set(values)) != 1:
            raise RuntimeError(f'Save FAT mirrors differ at cluster {cluster}')
    raw = volume.read_entry(entry)
    slots = []
    for bank in range(2):
        base = bank * 257 * 512
        head = raw[base:base + 512]
        payload = raw[base + 512:base + 257 * 512]
        if (head[:5] != b'K9S2\x01' or
                struct.unpack_from('<I', head, 8)[0] != int(record['rom_crc'], 16) or
                zlib.crc32(head[:32]) != struct.unpack_from('<I', head, 32)[0] or
                zlib.crc32(payload) != struct.unpack_from('<I', head, 28)[0]):
            continue
        slots.append(dict(bank=bank, generation=struct.unpack_from('<I', head, 20)[0],
                          mailbox=payload[:16].hex()))
    if not slots:
        raise RuntimeError('No independently CRC-verified snapshot')
    if hashlib.sha256(board.sd_read(0)).hexdigest() != record['mbr_sha256']:
        raise RuntimeError('MBR changed')
    return slots


def audit_created(board, record):
    """Audit a previous guarded first creation before retrying CPU tests."""
    import fat32
    slots = inspect_save(board, record)
    volume = fat32.Fat32(board.sd_read, deny_write)
    directory = volume.lookup('rom').cluster
    entry = volume.lookup(record['save_name'], directory)
    allowed = {}
    for cluster in range(record['cluster'], record['cluster'] + record['clusters']):
        for copy in range(volume.nfats):
            lba = volume.fat_lba + copy * volume.fat_size + cluster // 128
            allowed.setdefault(lba, set()).update(range(cluster % 128 * 4, cluster % 128 * 4 + 4))
    allowed.setdefault(entry.slot.lba, set()).update(range(entry.slot.offset, entry.slot.offset + 32))
    journal = (OUT / 'save_space.before.bin').read_bytes()
    changed = []
    for offset in range(0, len(journal), 516):
        lba = struct.unpack_from('<I', journal, offset)[0]
        before = journal[offset + 4:offset + 516]
        after = board.sd_read(lba)
        if before == after:
            continue
        changed.append(lba)
        if record['file_lba'] <= lba < record['file_lba'] + 514:
            continue
        if any(a != b and i not in allowed.get(lba, set()) for i, (a, b) in enumerate(zip(before, after))):
            raise RuntimeError(f'First creation modified protected bytes at LBA {lba}')
    result = dict(changed_sectors=changed, slots=slots, protected_bytes_identical=True)
    write_json('first_creation_audit.json', result)
    print('GBA_FIRST_CREATION_BYTE_AUDIT_PASS', len(changed), flush=True)


def exercise(board, restoring, existing=False):
    record = json.loads((OUT / 'preflight.json').read_text())
    if existing:
        audit_created(board, record)
    elif not restoring:
        # The first autonomous FAT write may proceed only if every guarded
        # allocation/metadata sector is still exactly the journaled value.
        journal = (OUT / 'save_space.before.bin').read_bytes()
        if len(journal) % 516:
            raise RuntimeError('Truncated save-space journal')
        for offset in range(0, len(journal), 516):
            lba = struct.unpack_from('<I', journal, offset)[0]
            if board.sd_read(lba) != journal[offset + 4:offset + 516]:
                raise RuntimeError(f'Save preflight no longer current at LBA {lba}; audit before writing')
    gba.native_start(board, NAME)
    time.sleep(2)
    board.send(k.CMD_MENU, 1)
    first = wait_saved(board)
    before = mailbox(board)
    time.sleep(.4)
    frozen = mailbox(board)
    second = gba.info(board)
    if before != frozen or first['frames'] != second['frames']:
        raise RuntimeError('ESC did not freeze CPU/PPU')
    if restoring:
        previous = json.loads((OUT / 'exercise.json').read_text())['after']
        if before['boots'] != (previous['boots'] + 1) % 256 or before['presses'] != previous['presses']:
            raise RuntimeError(f'Persistent restore mismatch: previous={previous}, now={before}')
    board.request(k.CMD_MENU, 0)
    end = time.monotonic() + .3
    while time.monotonic() < end:
        board.pad(1)
        time.sleep(1 / 60)
    board.pad(0)
    time.sleep(.25)
    board.send(k.CMD_MENU, 1)
    final = wait_saved(board)
    after = mailbox(board)
    if after['boots'] != before['boots'] or after['presses'] != (before['presses'] + 1) % 256:
        raise RuntimeError(f'Resume reset or A key failed: {before} -> {after}')
    if after['frames'] == before['frames'] or not after['loops']:
        raise RuntimeError('Game did not resume')
    slots = inspect_save(board, record)
    latest = max(slots, key=lambda item: item['generation'])
    if latest['generation'] != final['save_generation'] or latest['mailbox'] != after['hex']:
        raise RuntimeError('Latest committed snapshot differs from frozen battery RAM')
    result = dict(before=before, after=after, state=final, slots=slots)
    write_json('restore.json' if restoring else 'exercise.json', result)
    print('GBA_NATIVE_RESTORE_PASS' if restoring else 'GBA_NATIVE_EXERCISE_PASS', json.dumps(result), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=['preflight', 'exercise', 'restore', 'verify-files'])
    parser.add_argument('--existing-save', action='store_true', help='Audit an already-created diagnostic save before retrying exercise')
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    board = k.K9Game()
    try:
        if args.phase=='verify-files':
            import fat32
            volume=fat32.Fat32(board.sd_read,deny_write)
            manifest=json.loads((ROOT/'build/gba/native_backup/manifest.json').read_text(encoding='utf-8'))
            checked=[]
            for item in manifest['files']:
                current=volume.root_cluster
                parts=item['path'].split('/')
                for part in parts[:-1]:current=volume.lookup(part,current).cluster
                entry=volume.lookup(parts[-1],current)
                if not entry or hashlib.sha256(volume.read_entry(entry)).hexdigest()!=item['sha256']:
                    raise RuntimeError('Original file changed: '+item['path'])
                checked.append(item['path']);print('ORIGINAL_FILE_SHA256_PASS',item['path'],flush=True)
            result=dict(files=checked,mbr_unchanged=hashlib.sha256(board.sd_read(0)).hexdigest()==json.loads((OUT/'preflight.json').read_text())['mbr_sha256'])
            if not result['mbr_unchanged']:raise RuntimeError('MBR changed')
            write_json('original_files_verified.json',result)
            print('GBA_NATIVE_ORIGINAL_FILES_PASS',len(checked),flush=True)
        elif args.phase=='preflight':preflight(board)
        else:exercise(board,args.phase=='restore',args.existing_save)
    finally:
        board.pad(0)
        board.close()


if __name__ == '__main__':
    main()
