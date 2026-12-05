"""Guarded K9+ three-core Flash deployment, shared by GUI and CLI.

No SD writes, formatting or whole-chip erase. Fixed slots only; double-read
all three full slots before erasing, preserve their unknown tails.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import os
import sys
import time
import uuid

import k9game as k

ROOT = Path(sys.executable).resolve().parent if getattr(sys, 'frozen', False) else Path(__file__).resolve().parents[1]
MANIFEST = ROOT / ('firmware/firmware_release.json' if getattr(sys, 'frozen', False) else 'host/firmware_release.json')
SLOT_BYTES = 0x400000
ERASE_BYTES = 0x10000
SYNC = bytes.fromhex('aa995566')
DEFAULT_VIVADO = 'D:/XILINX/Vivado/2019.1/bin/vivado.bat'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load_release(manifest=MANIFEST, root=None):
    if root is None:
        root = ROOT if Path(manifest).resolve() == MANIFEST.resolve() and not getattr(sys, 'frozen', False) else Path(manifest).resolve().parent
    record = json.loads(Path(manifest).read_text(encoding='utf-8'))
    if record.get('board') != 'K9+ XC7A50T-FGG484 + XI050CD' or record.get('flash_jedec') != 'c22018':
        raise ValueError('Unsupported board or Flash in release manifest')
    images = {}
    for item in record['images']:
        name = item['slot']
        if name not in k.SLOTS or name in images or item['address'] != k.SLOTS[name]:
            raise ValueError('Invalid or duplicate fixed Flash slot')
        paths = {}
        for suffix in ('bit', 'bin'):
            path = (Path(root) / item[suffix]).resolve()
            if not path.is_relative_to(Path(root).resolve()):
                raise ValueError('Release path escapes project directory')
            data = path.read_bytes()
            if sha(data) != item[suffix + '_sha256']:
                raise ValueError(f'{name} {suffix} hash mismatch; use accepted release images')
            paths[suffix] = path
            paths[suffix + '_data'] = data
        bit, data = paths['bit_data'], paths['bin_data']
        erased = (len(data) + ERASE_BYTES - 1) // ERASE_BYTES * ERASE_BYTES
        if not 0x10000 <= len(data) <= 0x280000 or erased > SLOT_BYTES:
            raise ValueError(f'{name} image overlaps protected slot tail')
        if b'7a50tfgg484' not in bit[:150] or SYNC not in bit[:512] or SYNC not in data[:512]:
            raise ValueError(f'{name} is not the expected FPGA configuration image')
        if bit[bit.index(SYNC):] != data[data.index(SYNC):]:
            raise ValueError(f'{name} BIN is a stale/different BIT export')
        images[name] = dict(item, **paths, erased_bytes=erased)
    if not {'nes', 'gb', 'gba'}.issubset(images):
        raise ValueError('Release must contain NES, GB/GBC and GBA')
    return record, images


def deployment_directory():
    return Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'K9GameCenter' / 'firmware_backups' / (datetime.now().strftime('%Y%m%d_%H%M%S_') + uuid.uuid4().hex[:6])


def load_image(path, slot):
    """Load a user-selected XC7A50T BIT/BIN for one explicitly selected slot."""
    path = Path(path).resolve()
    if slot not in k.SLOTS or path.suffix.lower() not in ('.bit', '.bin'):
        raise ValueError('请选择 NES、GB/GBC、GBA 或 SNES 槽，以及 .bit/.bin 文件')
    raw = path.read_bytes(); data = raw
    if path.suffix.lower() == '.bit':
        try:
            n = int.from_bytes(raw[:2], 'big'); pos = 2+n
            if raw[pos:pos+3] != b'\x00\x01a': raise ValueError()
            pos += 2; fields = {}
            while raw[pos:pos+1] != b'e':
                tag = raw[pos:pos+1]; size = int.from_bytes(raw[pos+1:pos+3], 'big')
                if tag not in (b'a', b'b', b'c', b'd') or not size: raise ValueError()
                fields[tag] = raw[pos+3:pos+3+size]; pos += 3+size
            size = int.from_bytes(raw[pos+1:pos+5], 'big'); data = raw[pos+5:]
            if len(data) != size or fields.get(b'b', b'').rstrip(b'\x00') != b'7a50tfgg484': raise ValueError()
        except (IndexError, ValueError):
            raise ValueError('BIT 头无效、文件被截断或 FPGA 型号不是 XC7A50T-FGG484') from None
    erased = (len(data)+ERASE_BYTES-1)//ERASE_BYTES*ERASE_BYTES
    if not 0x10000 <= len(data) <= 0x280000 or SYNC not in data[:512]:
        raise ValueError('固件大小或同步头无效；请提供未压缩的 K9+ BIT/BIN')
    # IDCODE write must precede configuration frame data. Ignore silicon revision.
    pos = data.index(SYNC)+4; found = False
    while pos+4 <= len(data):
        word = int.from_bytes(data[pos:pos+4], 'big'); pos += 4
        if word in (0xffffffff, 0x20000000): continue
        kind, op = word >> 29, (word >> 27) & 3
        if kind != 1: break
        count, reg = word & 0x7ff, (word >> 13) & 0x3fff
        if pos+count*4 > len(data): break
        if op == 2 and reg == 12 and count == 1:
            found = int.from_bytes(data[pos:pos+4], 'big') & 0x0fffffff == 0x0362c093
            break
        pos += count*4
    if not found: raise ValueError('固件 IDCODE 不是 XC7A50T，拒绝烧录')
    return dict(slot=slot, address=k.SLOTS[slot], bin_data=data, erased_bytes=erased,
                source=str(path), source_sha256=sha(raw), bin_sha256=sha(data))


def deploy_file(board, path, slot, expected_sha, progress=lambda *a: None, log=print, output=None):
    image = load_image(path, slot)
    if image['source_sha256'] != expected_sha:
        raise ValueError('所选文件在确认后发生变化，请重新选择')
    require_safe_menu(board); flash_id(board); board.pad(0)
    out = Path(output) if output else deployment_directory(); out.mkdir(parents=True, exist_ok=False)
    report = dict(completed=False, source=image['source'], source_sha256=expected_sha, slot=slot)
    try:
        log(f'备份目录：{out}')
        before = read_flash(board, image['address'], SLOT_BYTES, progress, f'{slot} 备份')
        (out / f'{slot}_before.bin').write_bytes(before)
        report['backup_sha256'] = sha(before)
        report['write'] = write_slot(board, image, before, progress)
        report['completed'] = True
        log(f'{slot.upper()} 固化和全槽回读完成；重新启动后使用新固件')
        return out
    finally:
        (out / 'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding='utf-8')


def read_flash(board, address, size, progress=lambda *a: None, label='backup'):
    data = bytearray()
    if isinstance(getattr(board, 'sock', None), k.SerialTransport):
        for base in range(0, size, 16384):
            args = [(address + offset, min(512, size - offset))
                    for offset in range(base, min(size, base + 16384), 512)]
            for (location, count), (result, raw) in zip(args, board.read_many(k.CMD_FL_READ, args)):
                if result or len(raw) != count + 4:
                    raise RuntimeError(f'Flash read failed at {location:#x}')
                data.extend(raw[4:])
            progress(label, len(data), size)
        return bytes(data)
    for offset in range(0, size, 512):
        count = min(512, size - offset)
        result, raw = board.request(k.CMD_FL_READ, address + offset, count, timeout=1)
        if result or len(raw) != count + 4:
            raise RuntimeError(f'Flash read failed at {address + offset:#x}')
        data.extend(raw[4:])
        if offset % 65536 == 0 or offset + count == size:
            progress(label, offset + count, size)
    return bytes(data)


def require_safe_menu(board):
    result, raw = board.request(k.CMD_PING)
    if result:
        raise RuntimeError('Board status rejected')
    state = k.Status.parse(raw)
    if not state.menu_on:
        raise RuntimeError('先完成游戏内保存，再按 Esc 等待同步，并停在板上菜单后固化')
    if raw[12:16] == b'4GBA':
        import gba
        deadline = time.monotonic() + 90
        while True:
            save = gba.info(board)
            if save['fault'] or save['save_error']:
                raise RuntimeError('GBA 存档/运行错误，拒绝重配或烧录')
            if not save['dirty'] and not save['save_active'] and (save['paused'] or not save['rom_size']):
                break
            if time.monotonic() >= deadline:
                raise RuntimeError('GBA 存档同步未完成，拒绝烧录')
            time.sleep(.1)
    return state


def sd_snapshot(board, directory=None):
    """Read-only guard; no SD and no /rom are valid on a new board."""
    if not board.status().sd_ready:
        return dict(present=False)
    import fat32
    def deny(*args, **kwargs):
        raise RuntimeError('Firmware deployment never writes SD sectors')
    mbr = board.sd_read(0)
    try:
        volume = fat32.Fat32(board.sd_read, deny)
    except fat32.FatError as exc:
        raise RuntimeError(f'SD cannot be guarded; remove card and retry: {exc}') from exc
    result = dict(present=True, mbr_sha256=sha(mbr), files={})
    directory_entry = volume.lookup('rom')
    if not directory_entry:
        return result
    if not directory_entry.is_dir:
        raise RuntimeError('/rom exists but is not a directory')
    for entry in volume.entries(directory_entry.cluster):
        if entry.name in ('.', '..'):
            continue
        item = dict(size=entry.size, entry=entry.slot.entry.hex(), chain=volume.chain(entry.cluster))
        if not entry.is_dir and entry.name.lower().endswith('.sav'):
            raw = volume.read_entry(entry)
            item['sha256'] = sha(raw)
            if directory:
                # Removable-media names are not trusted local paths.
                target = Path(directory) / ('save_' + sha(entry.name.encode('utf-8'))[:16] + '.bin')
                with target.open('xb') as stream:
                    stream.write(raw)
                item['backup_file'] = target.name
        result['files'][entry.name] = item
    return result


def comparable_sd(snapshot):
    return dict(snapshot, files={name: {key: value for key, value in item.items() if key != 'backup_file'}
                                for name, item in snapshot.get('files', {}).items()})


def flash_id(board):
    result, data = board.request(k.CMD_FL_ID)
    if result or len(data) != 4 or data[1:][::-1].hex() != 'c22018':
        raise RuntimeError(f'Unexpected Flash ID: {data.hex()}; refusing erase')
    return data[1:][::-1].hex()


def write_slot(board, image, before, progress=lambda *a: None):
    """Recheck backup, skip identical images, erase only occupied sectors."""
    data, address = image['bin_data'], image['address']
    name, erased = image['slot'], image['erased_bytes']
    if read_flash(board, address, SLOT_BYTES, progress, f'{name} 写前核对') != before:
        raise RuntimeError(f'{name} Flash changed after backup; refusing erase')
    changed = before[:len(data)] != data
    if changed:
        result, _ = board.request(k.CMD_FL_UNPROT, timeout=2)
        if result:
            raise RuntimeError('Flash unlock rejected')
        for offset in range(0, erased, ERASE_BYTES):
            result, _ = board.request(k.CMD_FL_ERASE, address + offset, timeout=5, retries=2)
            if result:
                raise RuntimeError(f'{name} erase failed at {offset:#x}')
            progress(f'{name} 擦除', offset + ERASE_BYTES, erased)
        for offset in range(0, len(data), 256):
            page = data[offset:offset + 256].ljust(256, bytes([255]))
            if page != bytes([255]) * 256:
                result, _ = board.request(k.CMD_FL_PROG, address + offset, 0, page, timeout=1)
                if result:
                    raise RuntimeError(f'{name} program failed at {offset:#x}')
            if offset % 16384 == 0 or offset + 256 >= len(data):
                progress(f'{name} 写入', min(offset + 256, len(data)), len(data))
    after = read_flash(board, address, SLOT_BYTES, progress, f'{name} 全槽校验')
    if after[:len(data)] != data or after[erased:] != before[erased:]:
        raise RuntimeError(f'{name} image/protected tail mismatch; retain backup and recover with JTAG')
    if changed and after[len(data):erased] != bytes([255]) * (erased - len(data)):
        raise RuntimeError(f'{name} final erased-sector padding mismatch')
    if not changed and after != before:
        raise RuntimeError(f'{name} unchanged slot unexpectedly differs')
    return dict(slot=name, changed=changed, image_bytes=len(data), erased_bytes=erased if changed else 0,
                image_sha256=sha(data), full_slot_sha256=sha(after), protected_tail_identical=True)


def boot_slot(board, name, build, timeout=25):
    # Never retry a reboot just because its reply was lost.
    try:
        result, _ = board.request(k.CMD_REBOOT, k.SLOTS[name], timeout=1, retries=1)
        if result:
            raise RuntimeError(f'{name} reboot rejected')
    except k.K9Error:
        pass
    deadline = time.monotonic() + timeout
    time.sleep(1)
    while time.monotonic() < deadline:
        try:
            state = board.status()
            if state.build_id == int(build, 16) and state.menu_on:
                return dict(slot=name, build=f'{state.build_id:08x}', menu=True)
        except (k.K9Error, OSError):
            pass
        time.sleep(.2)
    raise RuntimeError(f'{name} Flash boot/version check failed')


def run_process(args, log, env=None):
    flags = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
    process = subprocess.Popen(args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, encoding='utf-8', errors='replace', creationflags=flags, env=env)
    for line in process.stdout:
        log(line.rstrip())
    if process.wait():
        raise RuntimeError('Vivado JTAG bootstrap failed; see deployment log')


def bootstrap_jtag(vivado, log, bit=None):
    if not Path(vivado).is_file():
        raise RuntimeError('选择有效的 vivado.bat 路径（新板JTAG引导需要）')
    import os
    environment = os.environ.copy()
    if bit is not None:
        environment['K9_BOOTSTRAP_BIT'] = str(Path(bit).resolve())
    else:
        environment.pop('K9_BOOTSTRAP_BIT', None)
    run_process([str(vivado), '-mode', 'batch', '-nojournal', '-nolog', '-source',
                 str(ROOT / 'scripts/deploy_bootstrap.tcl')], log, env=environment)


def deploy(board, bootstrap=False, vivado=DEFAULT_VIVADO, progress=lambda *a: None,
           log=print, manifest=MANIFEST, output=None):
    """Caller owns the only socket. Call only after explicit confirmation."""
    release, images = load_release(manifest)
    out = Path(output) if output else deployment_directory()
    out.mkdir(parents=True, exist_ok=False)
    report = dict(release=release['name'], completed=False, backups=[], slots=[], boots=[])
    log_file = (out / 'deploy.log').open('x', encoding='utf-8')
    def emit(message):
        log_file.write(str(message) + chr(10)); log_file.flush(); log(str(message))
    def journal():
        (out / 'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding='utf-8')
    try:
        emit(f'备份与报告：{out}')
        report['manifest_sha256'] = sha(Path(manifest).read_bytes())
        try:
            board.request(k.CMD_PING)
        except (k.K9Error, OSError):
            if not bootstrap:
                raise RuntimeError('板卡未连接；新板请选择 JTAG 引导，且只连接一块同型号板')
        else:
            require_safe_menu(board)
        # Running-game/save errors are deliberately not swallowed by fallback.
        if bootstrap:
            emit('JTAG 临时引导 NES，不写配置Flash；请勿连接第二块板')
            bootstrap_jtag(vivado, emit, images['nes']['bit'])
            deadline = time.monotonic() + 25
            while True:
                try:
                    state = board.status()
                    if state.build_id == int(images['nes']['build'], 16):
                        break
                except (k.K9Error, OSError):
                    pass
                if time.monotonic() >= deadline:
                    raise RuntimeError('JTAG后网口未就绪；检查本机网卡/供电/网线')
                time.sleep(.25)
        require_safe_menu(board)
        board.pad(0)
        report['flash_id'] = flash_id(board)
        baseline = sd_snapshot(board, out)
        report['sd_before'] = baseline
        journal()
        originals = {}
        for name in images:
            address = k.SLOTS[name]
            emit(f'{name}：完整4MiB双读备份')
            raw = read_flash(board, address, SLOT_BYTES, progress, f'{name} 备份')
            path = out / f'{name}_before.bin'
            with path.open('xb') as stream:
                stream.write(raw)
            if read_flash(board, address, SLOT_BYTES, progress, f'{name} 备份复核') != raw:
                raise RuntimeError(f'{name} backup double-read mismatch; no erase performed')
            originals[name] = raw
            report['backups'].append(dict(slot=name, address=address, size=len(raw), sha256=sha(raw), path=path.name))
            journal()
        emit('全部备份完成；依次写 GB/GBC、GBA、NES（启动槽最后写）')
        for name in (n for n in ('gb', 'gba', 'snes', 'nes') if n in images):
            require_safe_menu(board)
            if flash_id(board) != report['flash_id']:
                raise RuntimeError('Flash identity changed during deployment')
            result = write_slot(board, images[name], originals[name], progress)
            report['slots'].append(result); journal()
            emit(f'{name}：' + ('写入/读回/尾部保护通过' if result['changed'] else '镜像相同，跳过擦写；全槽校验通过'))
        for name in (n for n in ('gb', 'gba', 'snes', 'nes') if n in images):
            emit(f'{name}：从Flash启动并核对版本')
            report['boots'].append(boot_slot(board, name, images[name]['build'])); journal()
        if comparable_sd(sd_snapshot(board)) != comparable_sd(baseline):
            raise RuntimeError('SD目录/存档改变；备份保留，请检查报告')
        report.update(completed=True, sd_unchanged=True)
        journal(); emit('固化完成：所选槽校验/Flash启动通过，已回NES菜单；未做物理断电测试')
        return out
    except Exception as exc:
        report['error'] = str(exc); journal()
        emit(f'固化中止：{exc}；备份保留在 {out}，不要盲目重试')
        raise
    finally:
        log_file.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bind'); parser.add_argument('--ip'); parser.add_argument('--port')
    parser.add_argument('--bootstrap-jtag', action='store_true')
    parser.add_argument('--vivado', default=DEFAULT_VIVADO)
    parser.add_argument('--check', action='store_true', help='Local validation; no network/JTAG')
    parser.add_argument('--yes', action='store_true', help='Permit replacing the three fixed Flash slots')
    args = parser.parse_args()
    if args.check:
        record, images = load_release()
        print('FIRMWARE_RELEASE_CHECK_PASS', record['name'], [(n, v['build']) for n, v in images.items()])
        return
    if not args.yes:
        parser.error('Use game center confirmation, or --yes after saving and opening the board menu')
    board = k.K9Game(args.bind, args.ip, port=args.port)
    try:
        deploy(board, args.bootstrap_jtag, args.vivado)
    finally:
        board.close()


if __name__ == '__main__':
    main()
