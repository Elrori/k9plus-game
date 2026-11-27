"""Explicit Ethernet/JTAG native-ROM acceptance test (not run by unit tests).

Backs up every sector before the first host write. Existing card files are
never deleted or replaced. Keeps migrated original games in /rom on success.
Use --prepare to save the current card games and pre-change sector snapshot;
use --test after JTAG loading the new NES core, --switch after both flash slots
have been updated. Test files use the reserved prefix K9 Native Test.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import struct
import sys
import time
from types import SimpleNamespace

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import fat32
import k9game as k

OUT = ROOT / "build" / "native_acceptance"


def wait_game(board, index, seconds=45):
    deadline = time.monotonic() + seconds
    last = None
    while time.monotonic() < deadline:
        try:
            last = board.status()
            if last.current_game == index and last.loader_done and not last.load_error and last.state == 2:
                return last
        except k.K9Error:
            pass
        time.sleep(0.05)
    raise AssertionError(f"game {index} did not load: {last}")


def prepare(board):
    OUT.mkdir(parents=True, exist_ok=True)
    manifest = OUT / "original.json"
    if manifest.exists():
        print("Existing original snapshot retained")
        return
    _, raw = board.request(k.CMD_PING)
    base = struct.unpack_from("<I", raw, 40)[0]
    assert not raw[44] & 2, "prepare must run before /rom migration"
    header = board.sd_read(base)
    assert header[:8] == k.LIB_MAGIC
    count, directory = struct.unpack_from("<II", header, 12)
    saved = {"mbr_sha256": hashlib.sha256(board.sd_read(0)).hexdigest(), "games": []}
    roms = OUT / "original_roms"
    roms.mkdir(exist_ok=True)
    for i in range(count):
        record = board.sd_read(base + directory + i // 8)[(i % 8)*64:(i % 8 + 1)*64]
        name = record[:48].split(b"\0")[0].decode("ascii", "replace")
        lba, size = struct.unpack_from("<II", record, 48)
        kind = record[60]
        suffix = {1: ".nes", 2: ".gb", 3: ".gbc"}[kind]
        name = "".join(c if c not in '<>:"/\\|?*' else "_" for c in name) + suffix
        data = b"".join(board.sd_read(base + lba + s) for s in range(-(-size // 512)))[:size]
        (roms / name).write_bytes(data)
        saved["games"].append({"name": name, "sha256": hashlib.sha256(data).hexdigest()})
        print("Saved original", name, size, flush=True)
    vol = fat32.Fat32(board.sd_read, None)
    # The old library and unrelated root files are retained; save fingerprints.
    saved["root"] = [{"name": e.name, "cluster": e.cluster, "size": e.size}
                       for e in vol.entries()]
    (OUT / "mbr.bin").write_bytes(board.sd_read(0))
    manifest.write_text(json.dumps(saved, ensure_ascii=False, indent=2), encoding="utf-8")
    print("PREPARE_PASS", flush=True)


def test(board):
    OUT.mkdir(parents=True, exist_ok=True)
    _, raw = board.request(k.CMD_PING)
    assert raw[44] & 2 == 0, "first native test expects no /rom yet"
    journal_path = OUT / "sd_before_native_writes.bin"
    assert not journal_path.exists(), "test journal exists: review before retrying"
    written = set()
    write = board.sd_write_blocks
    with journal_path.open("xb") as journal:
        def guarded(blocks, *args, **kwargs):
            for lba, data in blocks:
                if lba not in written:
                    journal.write(struct.pack("<I", lba) + board.sd_read(lba))
                    journal.flush()
                    written.add(lba)
            return write(blocks, *args, **kwargs)
        board.sd_write_blocks = guarded
        k.cmd_sd_write(board, SimpleNamespace(roms=[str(OUT / "original_roms")], raw=False, legacy=False,
                                             replace=False, verify=True))
        status = board.status()
        assert status.lib_valid and status.game_count >= 2
        vol, directory = k.native_volume(board)
        original = json.loads((OUT / "original.json").read_text(encoding="utf-8"))
        for item in original["games"]:
            data = vol.read_entry(vol.lookup(item["name"], directory))
            assert hashlib.sha256(data).hexdigest() == item["sha256"]
        # Add and replace an isolated trainer file, then remove exactly that file.
        nes = next((OUT / "original_roms").glob("*.nes")).read_bytes()
        header = bytearray(nes[:16]); header[6] |= 4
        trainer = bytes(header) + b"T"*512 + nes[16:]
        path = OUT / "K9 Native Test Trainer.nes"
        path.write_bytes(trainer)
        args = SimpleNamespace(roms=[str(path)], raw=False, legacy=False, replace=False, verify=True)
        k.cmd_sd_write(board, args)
        try:
            k.cmd_sd_write(board, args)
            raise AssertionError("duplicate upload was accepted")
        except k.K9Error:
            pass
        args.replace = True
        k.cmd_sd_write(board, args)
        vol, directory = k.native_volume(board)
        games = [e for e in vol.entries(directory) if not e.is_dir and pathlib.Path(e.name).suffix.lower() in (".nes", ".gb", ".gbc")]
        index = next(i for i, e in enumerate(games) if e.name == path.name)
        board.send(k.CMD_SELECT, index)
        print("Trainer game:", wait_game(board, index).describe(), flush=True)
        board.send(k.CMD_MENU, 1)
        k.cmd_sd_delete(board, SimpleNamespace(names=[path.name]))
        assert k.native_volume(board)[0].lookup(path.name, directory) is None
        assert board.status().game_count == len(original["games"])
        assert hashlib.sha256(board.sd_read(0)).hexdigest() == original["mbr_sha256"]
        vol = fat32.Fat32(board.sd_read, None)
        for before in original["root"]:
            entry = vol.lookup(before["name"])
            assert entry and entry.cluster == before["cluster"] and entry.size == before["size"]
        print("BOARD_NATIVE_ADD_REPLACE_DELETE_PASS", flush=True)


def switch(board):
    vol, directory = k.native_volume(board)
    games = [e for e in vol.entries(directory) if not e.is_dir and pathlib.Path(e.name).suffix.lower() in (".nes", ".gb", ".gbc")]
    for ext in (".gb", ".nes", ".gbc", ".nes"):
        index = next(i for i, e in enumerate(games) if pathlib.Path(e.name).suffix.lower() == ext)
        board.send(k.CMD_MENU, 1)
        time.sleep(0.1)
        board.send(k.CMD_SELECT, index)
        status = wait_game(board, index)
        assert board.sd_read(vol.cluster_lba(vol.lookup("K9BOOT.REQ").cluster)) == bytes(512)
        print(f"Cross-core {ext} game {index}, build {status.build_id:08x}: PASS", flush=True)
    board.send(k.CMD_MENU, 1)
    print("BOARD_NATIVE_MULTIBOOT_PASS", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--prepare", action="store_true")
    group.add_argument("--test", action="store_true")
    group.add_argument("--switch", action="store_true")
    args = parser.parse_args()
    board = k.K9Game()
    try:
        (prepare if args.prepare else test if args.test else switch)(board)
    finally:
        board.close()
