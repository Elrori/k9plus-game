"""GBA diagnostics plus native-menu launch; legacy volatile firmware supported."""
from pathlib import Path
import argparse
import hashlib
import io
import json
import struct
import time
import zipfile
import k9game as k


def validate_rom(data, max_size=0x780000):
    if data[:4] == b'PK\x03\x04':
        raise ValueError('This .gba is a ZIP archive; extract the actual ROM first')
    if len(data)<192 or data[0xb2]!=0x96 or ((sum(data[0xa0:0xbd])+data[0xbd]+0x19)&255):
        raise ValueError('Invalid GBA header/checksum; refusing to execute')
    if len(data)>max_size:
        raise ValueError('ROM exceeds resident 7.5 MiB limit' if max_size==0x780000 else 'ROM exceeds GBA 32 MiB limit')


def read_rom_file(path, max_size=0x2000000):
    """Read raw GBA or one ROM in a ZIP mislabeled .gba; never modify source."""
    path = Path(path)
    data = path.read_bytes()
    if data[:4] == b'PK\x03\x04':
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                members = [item for item in archive.infolist()
                           if not item.is_dir() and item.filename.lower().endswith('.gba')
                           and '__MACOSX' not in item.filename.replace('\\', '/').split('/')
                           and not item.filename.replace('\\', '/').split('/')[-1].startswith('._')]
                if len(members) != 1:
                    raise ValueError(f'{path.name}: ZIP must contain exactly one .gba ROM; found {len(members)}')
                member = members[0]
                if member.flag_bits & 1:
                    raise ValueError(f'{path.name}: encrypted ZIP is not supported')
                if member.file_size > max_size:
                    raise ValueError(f'{path.name}: archived ROM exceeds {max_size / 1048576:g} MiB limit')
                with archive.open(member) as stream:
                    data = stream.read(max_size + 1)
                if len(data) != member.file_size:
                    raise ValueError(f'{path.name}: archived ROM size mismatch')
        except (zipfile.BadZipFile, EOFError, RuntimeError, NotImplementedError) as exc:
            raise ValueError(f'{path.name}: invalid or unsupported ZIP: {exc}') from exc
        print(f'{path.name}: ZIP container detected; importing its ROM bytes ({len(data)} bytes), source unchanged')
    validate_rom(data, max_size)
    return data


def info(board):
    result, data = board.request(0x70)
    if result or len(data) != 128 or data[12:16] != b'4GBA':
        raise k.K9Error('Not the K9 GBA firmware; select a GBA game first')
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
                rom_size=struct.unpack_from('<I',data,80)[0],
                backup_type=data[84], dirty=bool(data[85]), save_active=bool(data[86]),
                save_error=data[87], save_generation=struct.unpack_from('<I',data,88)[0],
                rom_crc=f'{struct.unpack_from("<I",data,92)[0]:08X}',
                profile_stalls=struct.unpack_from('<I',data,96)[0],
                profile_cycles=struct.unpack_from('<I',data,100)[0],
                audio_samples=struct.unpack_from('<I',data,104)[0],
                audio_underruns=struct.unpack_from('<I',data,108)[0],
                miss_profile_supported=status.build_id in (0x6b0af008,0x6b0a0008,0x6b0ac009,0x6b0af009,0x6b0a0009),
                profile_map=struct.unpack_from('<I',data,112)[0],
                profile_token=struct.unpack_from('<I',data,116)[0],
                profile_transfer=struct.unpack_from('<I',data,120)[0],
                profile_fill=struct.unpack_from('<I',data,124)[0])


def native_shell(board):
    result, raw = board.request(k.CMD_PING)
    return not result and len(raw) >= 48 and raw[46:48] == b'G4'


def native_start(board, filename, timeout=180):
    """Use exactly the FPGA's real /rom ordering, including all four systems."""
    board.send(k.CMD_MENU, 1)
    board.lib_reload()
    volume, directory = k.native_volume(board)
    _, raw = board.request(k.CMD_PING)
    entries = [e for e in volume.entries(directory) if not e.is_dir and
               not e.slot.entry[11] & 6 and e.size >= 16 and
               Path(e.name).suffix.lower() in (('.nes', '.gb', '.gbc', '.gba', '.sfc', '.smc') if raw[44]&4 else ('.nes', '.gb', '.gbc', '.gba'))]
    if raw[44]&4:
        entries.sort(key=lambda e: Path(e.name).suffix.lower() in ('.sfc', '.smc'))
    entries=entries[:512]
    index = next((i for i, entry in enumerate(entries) if entry.name.casefold() == filename.casefold()), None)
    if index is None:
        raise k.K9Error('ROM not found in the first 512 menu entries')
    board.send(k.CMD_SELECT, index)
    deadline = time.monotonic()+timeout
    while time.monotonic() < deadline:
        try:
            status = board.status()
            if status.load_error:
                raise k.K9Error('Native loader/save failed; check GBA status')
            if status.current_game == index and status.loader_done and status.state == 2:
                return index
        except k.K9Error as exc:
            if 'no reply' not in str(exc):
                raise
        time.sleep(.08)
    raise k.K9Error('Native ROM launch timed out')


def backup_type(data):
    return (2 if b'FLASH1M_V' in data else 1 if b'FLASH512_V' in data or b'FLASH_V' in data
            else 4 if b'EEPROM_V' in data else 3 if b'SRAM_V' in data or b'SRAM_F_V' in data else 0)


def sd_games(board):
    """Explicit stop + read-only FAT enumeration, also for GUI selection."""
    import fat32
    if native_shell(board):
        board.send(k.CMD_MENU, 1)
        volume, directory = k.native_volume(board)
        return [(e.name, e.size) for e in volume.entries(directory)
                if not e.is_dir and e.name.lower().endswith('.gba')]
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
    """Select a native /rom game; legacy experimental paging is read-only.

    Native firmware may flush a save and update K9BOOT.REQ when switching cores.
    """
    import fat32
    if native_shell(board):
        native_start(board, filename)
        return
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
    if native_shell(board):
        from types import SimpleNamespace
        data = read_rom_file(path)
        board.send(k.CMD_MENU, 1)
        volume, directory = k.native_volume(board, create=True)
        existing = volume.lookup(path.name, directory)
        if existing is not None:
            if volume.read_entry(existing) != data:
                raise k.K9Error('Different same-name ROM exists on SD; use explicit replace')
        else:
            k.cmd_sd_add(board, SimpleNamespace(roms=[str(path)], replace=False, verify=verify))
        native_start(board, path.name)
        return
    data = read_rom_file(path, 0x780000)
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
    p.add_argument('--bind'); p.add_argument('--ip'); p.add_argument('--port')
    sp = p.add_subparsers(dest='cmd', required=True)
    sp.add_parser('status')
    lp = sp.add_parser('load'); lp.add_argument('path', type=Path);lp.add_argument('--no-verify', action='store_true')
    sd = sp.add_parser('load-sd');sd.add_argument('filename',help='Existing .gba filename inside /rom')
    ss = sp.add_parser('screenshot');ss.add_argument('path', type=Path)
    pp = sp.add_parser('press');pp.add_argument('mask', type=lambda x:int(x,0));pp.add_argument('--seconds',type=float,default=0.2)
    sp.add_parser('stop')
    sp.add_parser('resume')
    sp.add_parser('save')
    a = p.parse_args()
    board = k.K9Game(bind=a.bind,ip=a.ip,port=a.port)
    try:
        # A native launch is valid from NES/GB as well: do not send GBA-only
        # diagnostics before SELECT has had a chance to switch the core.
        if a.cmd in ('load', 'load-sd') and native_shell(board):
            print('NATIVE_MENU_LAUNCH')
        else:
            print(json.dumps(info(board),ensure_ascii=False))
        if a.cmd=='load':load(board,a.path,not a.no_verify)
        elif a.cmd=='load-sd':load_sd(board,a.filename)
        elif a.cmd=='screenshot':screenshot(board,a.path)
        elif a.cmd=='stop':board.send(0x30,1)
        elif a.cmd=='resume':board.request(k.CMD_MENU,0)
        elif a.cmd=='save':
            result,_=board.request(0x76)
            if result:raise k.K9Error('Save command refused')
            deadline=time.monotonic()+30
            while time.monotonic()<deadline:
                state=info(board)
                if state['save_error']:raise k.K9Error(f"Save failed: {state['save_error']}")
                if not state['dirty'] and not state['save_active']:break
                time.sleep(.1)
            else:raise k.K9Error('Save timed out')
        elif a.cmd=='press':
            end=time.monotonic()+a.seconds
            while time.monotonic()<end:
                board.pad(a.mask);time.sleep(1/60)
            board.pad(0)
    finally:
        board.close()


if __name__=='__main__':main()
