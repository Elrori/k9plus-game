"""Experimental volatile GBA bring-up client. Does not write SD or Flash."""
from pathlib import Path
import argparse
import hashlib
import json
import struct
import time
import k9game as k


def validate_rom(data, max_size=0x780000):
    if data[:4] == b'PK\x03\x04':
        raise ValueError('This .gba is a ZIP archive; extract the actual ROM first')
    if len(data)<192 or data[0xb2]!=0x96 or ((sum(data[0xa0:0xbd])+data[0xbd]+0x19)&255):
        raise ValueError('Invalid GBA header/checksum; refusing to execute')
    if len(data)>max_size:
        raise ValueError('ROM exceeds resident 7.5 MiB limit' if max_size==0x780000 else 'ROM exceeds GBA 32 MiB limit')


def info(board):
    result, data = board.request(0x70)
    if result or len(data) != 128 or data[12:16] != b'4GBA':
        raise k.K9Error('Not the experimental K9 GBA firmware')
    status = k.Status.parse(data)
    return dict(build=f'{status.build_id:08x}', running=status.state == 2,
                busy=status.sdram_busy, phase=status.phase,
                pc=f'{struct.unpack_from("<I", data, 48)[0]:08x}',
                frames=struct.unpack_from('<I', data, 52)[0],
                pixels=struct.unpack_from('<I', data, 56)[0],
                transactions=struct.unpack_from('<I', data, 60)[0],
                loaded=struct.unpack_from('<I', data, 64)[0], fault=bool(data[68]),
                joy=status.joy1, paged=bool(data[69]), paused=bool(data[70]),
                paging_supported=bool(data[71]),
                hits=struct.unpack_from('<I',data,72)[0],
                misses=struct.unpack_from('<I',data,76)[0],
                rom_size=struct.unpack_from('<I',data,80)[0])


def backup_type(data):
    return (2 if b'FLASH1M_V' in data else 1 if b'FLASH512_V' in data or b'FLASH_V' in data
            else 4 if b'EEPROM_V' in data else 3 if b'SRAM_V' in data or b'SRAM_F_V' in data else 0)


def sd_games(board):
    """Explicit stop + read-only FAT enumeration, also for GUI selection."""
    import fat32
    if not info(board)['paging_supported']:raise k.K9Error('This firmware has no SD paging support')
    board.request(0x30,1);time.sleep(.06)
    result,_=board.request(k.CMD_SD_INIT,timeout=5)
    if result:raise k.K9Error('SD initialization failed')
    def deny(_):raise RuntimeError('GBA SD selection is strictly read-only')
    volume=fat32.Fat32(board.sd_read,deny)
    directory=volume.lookup('rom')
    if directory is None or not directory.is_dir:return []
    return [(e.name,e.size) for e in volume.entries(directory.cluster)
            if not e.is_dir and e.name.lower().endswith('.gba') and 192<=e.size<=0x2000000]


def load_sd(board, filename):
    """Start an existing /rom FAT file; absolutely no SD/Flash writes."""
    import fat32
    from gba_probe import build_rom_map
    if not info(board)['paging_supported']:
        raise k.K9Error('This firmware has no SD paging support')
    board.request(0x30,1);time.sleep(.06)
    result,_=board.request(k.CMD_SD_INIT,timeout=5)
    if result:raise k.K9Error('SD initialization failed')
    def deny(_):raise RuntimeError('load_sd is strictly read-only')
    volume=fat32.Fat32(board.sd_read,deny)
    directory=volume.lookup('rom')
    if directory is None or not directory.is_dir:raise k.K9Error('No /rom directory; copy a .gba file there first')
    entry=volume.lookup(filename,directory.cluster)
    if entry is None or entry.is_dir or not entry.name.lower().endswith('.gba'):
        raise k.K9Error('Expected an existing /rom/*.gba file')
    mapping=build_rom_map(volume,entry)
    data=bytearray();read_progress=k.progress_bar('verify')
    for sector in range(mapping.sectors):
        data.extend(board.sd_read(mapping.lba(sector)))
        if sector%128==0 or sector+1==mapping.sectors:read_progress(min(len(data),entry.size),entry.size)
    data=bytes(data[:entry.size]);validate_rom(data,0x2000000)
    if len(data)%4:raise ValueError('Paged ROM must be word aligned')
    result,_=board.request(0x73,len(data),backup_type(data),timeout=4)
    if result:raise k.K9Error('PAGED_BEGIN refused')
    table=b''.join(struct.pack('<I',mapping.lba(sector)) for sector in range(mapping.sectors))
    progress=k.progress_bar('write')
    for offset in range(0,len(table),1024):
        chunk=table[offset:offset+1024]
        result,payload=board.request(0x21,offset,len(chunk),chunk,timeout=1)
        if result or payload!=struct.pack('<I',offset+len(chunk)):raise k.K9Error('FAT map upload failed')
        progress(offset+len(chunk),len(table))
    if read_mem(board,0x700000,len(table))!=table:raise k.K9Error('FAT map readback mismatch')
    result,_=board.request(0x74,volume.data_lba,volume.part_lba+volume.total)
    if result:raise k.K9Error('FAT data bounds refused')
    result,_=board.request(0x22)
    if result:raise k.K9Error('Paged start refused')
    print('GBA_SD_STARTED',entry.name,'bytes='+str(len(data)),'sha256='+hashlib.sha256(data).hexdigest())


def read_mem(board, address, size, progress=None):
    if address % 4 or size % 4:
        raise ValueError('word-aligned memory read required')
    data = bytearray()
    for offset in range(0, size, 1024):
        count = min(1024, size-offset)
        result, payload = board.request(0x52, address+offset, count)
        if (result or len(payload) != count+4 or
                struct.unpack_from('<I', payload)[0] != address+offset):
            raise k.K9Error(f'memory read failed at {address+offset:06x}')
        data.extend(payload[4:])
        if progress:
            progress(len(data), size)
    return bytes(data)


def load(board, path, verify=True):
    data = path.read_bytes()
    validate_rom(data)
    if not 192 <= len(data) <= 0x780000:
        raise ValueError('resident bring-up ROM must be 192 bytes to 7.5 MiB')
    if len(data) % 4:
        data += bytes([255]) * (-len(data) % 4)
    backup = backup_type(data)
    board.request(0x30, 1)
    time.sleep(0.05)
    result, _ = board.request(0x20, len(data), backup, timeout=4.0)
    if result:
        raise k.K9Error('LOAD_BEGIN refused')
    offset = 0
    start = time.monotonic()
    progress = -1
    upload_progress = k.progress_bar('write')
    stalled = 0
    while offset < len(data):
        chunk = data[offset:offset+1024]
        result, payload = board.request(0x21, offset, len(chunk), chunk, timeout=1.0)
        if len(payload) != 4:
            raise k.K9Error('bad LOAD_DATA response')
        next_offset, = struct.unpack('<I', payload)
        if next_offset not in (offset, offset+len(chunk)):
            raise k.K9Error(f'unexpected offset {next_offset}')
        if result:
            raise k.K9Error(f'load refused at {offset}: result={result}')
        stalled = stalled + 1 if next_offset == offset else 0
        if stalled >= 3:
            raise k.K9Error(f'load made no progress at {offset}')
        offset = next_offset
        upload_progress(offset, len(data))
        percent = offset*100//len(data)
        if percent//10 != progress:
            progress = percent//10
            print(f'upload {percent}% ({offset}/{len(data)})', flush=True)
    if verify:
        # Full readback is deliberate: it checks packed addressing, all byte
        # lanes and bank/row boundaries before letting the CPU execute.
        actual = read_mem(board, 0, len(data), k.progress_bar('verify'))
        if actual != data:
            mismatch = next(i for i, pair in enumerate(zip(actual, data)) if pair[0] != pair[1])
            raise k.K9Error(f'ROM readback mismatch at 0x{mismatch:x}: '
                            f'{actual[mismatch]:02x}!={data[mismatch]:02x}')
        print('ROM_READBACK_PASS sha256=' + hashlib.sha256(actual).hexdigest())
    result, _ = board.request(0x22)
    if result:
        raise k.K9Error('LOAD_END refused')
    print(f'GBA_STARTED elapsed={time.monotonic()-start:.2f}s')


def read_frame(board):
    from PIL import Image
    pixels = []
    for y in range(160):
        result, row = board.request(0x40, y)
        if result or len(row) != 484 or struct.unpack_from('<I',row)[0]!=y:
            raise k.K9Error('bad GBA RGB555 screenshot response')
        for (p,) in struct.iter_unpack('<H', row[4:]):
            pixels.append((((p >> 10) & 31)*255//31, ((p >> 5) & 31)*255//31, (p & 31)*255//31))
    image = Image.new('RGB', (240,160))
    image.putdata(pixels)
    return image


def screenshot(board, path):
    from PIL import Image
    image=read_frame(board)
    image.resize((960,640), Image.Resampling.NEAREST).save(path)
    print(path.resolve())


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--bind'); p.add_argument('--ip')
    sp = p.add_subparsers(dest='cmd', required=True)
    sp.add_parser('status')
    lp = sp.add_parser('load'); lp.add_argument('path', type=Path);lp.add_argument('--no-verify', action='store_true')
    sd = sp.add_parser('load-sd');sd.add_argument('filename',help='Existing .gba filename inside /rom; read-only')
    ss = sp.add_parser('screenshot');ss.add_argument('path', type=Path)
    pp = sp.add_parser('press');pp.add_argument('mask', type=lambda x:int(x,0));pp.add_argument('--seconds',type=float,default=0.2)
    sp.add_parser('stop')
    a = p.parse_args()
    board = k.K9Game(bind=a.bind,ip=a.ip)
    try:
        print(json.dumps(info(board),ensure_ascii=False))
        if a.cmd=='load':load(board,a.path,not a.no_verify)
        elif a.cmd=='load-sd':load_sd(board,a.filename)
        elif a.cmd=='screenshot':screenshot(board,a.path)
        elif a.cmd=='stop':board.request(0x30,1)
        elif a.cmd=='press':
            end=time.monotonic()+a.seconds
            while time.monotonic()<end:
                board.pad(a.mask);time.sleep(1/60)
            board.pad(0)
    finally:
        board.close()


if __name__=='__main__':main()
