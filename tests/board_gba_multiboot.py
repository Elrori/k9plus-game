"""Explicit release acceptance: GBA -> NES -> GBC -> GBA with save restore.

Requires the sealed GBA release already verified in its Flash slot. Uses the
original SRAM diagnostic, existing Jackal and Tetris files, and K9BOOT.REQ.
Never formats SD, overwrites a ROM, or programs Flash.
"""
import json
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k
from board_gba_native import NAME, mailbox, wait_saved


def main():
    board = k.K9Game()
    record = {}
    try:
        gba.native_start(board, NAME)
        time.sleep(.8)
        board.send(k.CMD_MENU, 1)
        record['before_status'] = wait_saved(board)
        before = mailbox(board)
        for name, kind in [('Jackal.nes', 'NES'), ('Tetris DX (World) (SGB Enhanced).gbc', 'GBC')]:
            gba.native_start(board, name)
            status = board.status()
            if not status.loader_done or status.load_error or status.menu_on:
                raise RuntimeError((name, status))
            result, raw = board.request(k.CMD_PING)
            if result or raw[46:48] != b'G4' or raw[12:16] == b'4GBA':
                raise RuntimeError('Did not switch out of GBA')
            record[kind] = dict(build=f'{status.build_id:08x}', index=status.current_game,
                                games=status.game_count, loaded=status.loader_done)
            print('FORMAL_CORE_SWITCH_PASS', kind, json.dumps(record[kind]), flush=True)
        gba.native_start(board, NAME)
        time.sleep(.8)
        board.send(k.CMD_MENU, 1)
        record['after_status'] = wait_saved(board)
        after = mailbox(board)
        if (after['boots'] != (before['boots'] + 1) % 256 or
                after['presses'] != before['presses'] or not after['frames']):
            raise RuntimeError(f'Cross-core persistent restore failed: {before} -> {after}')
        text = board.text_ram()
        if b'GBA' not in text or b'Jackal' not in text:
            raise RuntimeError('Formal menu text did not include systems and games')
        record.update(before=before, after=after, menu_text_checked=True)
        (ROOT / 'build/gba/native_acceptance/multiboot.json').write_text(json.dumps(record, indent=2) + '\n')
        print('GBA_FORMAL_MULTIBOOT_SAVE_PASS', json.dumps(record), flush=True)
    finally:
        board.pad(0)
        board.close()


if __name__ == '__main__':
    main()
