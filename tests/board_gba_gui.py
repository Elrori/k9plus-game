"""Real Tk/worker/UDP GBA acceptance; no SD or Flash writes."""
import json
from pathlib import Path
import sys
import time
import tkinter as tk

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k
from k9gui import K9App


def main():
    root = tk.Tk()
    app = K9App(root)
    failures = []
    root.report_callback_exception = lambda exc, value, tb: failures.append(str(value))
    record = {}

    def pump(seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            root.update()
            time.sleep(.01)
        assert not failures, failures

    def idle(timeout=120):
        deadline = time.monotonic() + timeout
        while app.pending or app.busy:
            pump(.03)
            assert time.monotonic() < deadline, app.task.get()
        assert app.task.get() != '操作失败，见提示', app.log.get('1.0', 'end')

    def probe(callback):
        # No competing UDP sockets: stop and join the worker's task first,
        # and perform all round trips on its own socket while it is idle.
        app.worker.set_pad(0, False)
        original = app.worker.execute
        def execute(action, data):
            if action == 'acceptance_probe':
                record['probe'] = callback(app.worker.board)
            else:
                original(action, data)
        app.worker.execute = execute
        app.submit('acceptance_probe'); idle()
        app.worker.execute = original
        return record.pop('probe')

    try:
        app.connect(); idle()
        assert app.connected and app.gba_mode
        assert str(app.gba_sd_button['state']) == 'normal'
        assert all(str(button['state']) == 'disabled' for button in app.sd_buttons)
        print('GBA_GUI_REAL_CONNECT_PASS', flush=True)
        listed = []
        app.choose_gba_sd = lambda games: listed.extend(games)
        app.submit('gba_sd_list'); idle(); pump(.15)
        assert any(name == 'K9 GBA Test Mario.gba' for name, size in listed), listed
        record['sd_games'] = listed
        print('GBA_GUI_REAL_SD_LIST_PASS', listed, flush=True)
        app.submit('gba_sd_load', 'K9 GBA Test Mario.gba'); idle(); pump(2)
        status = probe(gba.info)
        assert status['running'] and status['paged'] and not status['fault'], status
        record['loaded'] = status
        print('GBA_GUI_REAL_SD_LOAD_PASS', flush=True)
        # Key mapping is exercised through the actual Tk focus/key handlers.
        root.focus_force(); app.pad.focus_set(); pump(.1)
        app.key_press(type('Key', (), {'keysym': 'q'})()); pump(.08)
        assert app.worker.joy == 0x400
        app.key_release(type('Key', (), {'keysym': 'q'})()); pump(.08)
        assert app.worker.joy == 0
        app.key_press(type('Key', (), {'keysym': 'e'})()); pump(.08)
        assert app.worker.joy == 0x800
        app.bind_entry.focus_set(); pump(.08)
        assert app.worker.joy == 0
        app.release_all()
        print('GBA_GUI_REAL_LR_FOCUS_RELEASE_PASS', flush=True)
        for cycle in range(3):
            app.submit('menu'); idle()
            assert not probe(gba.info)['running']
            app.submit('resume'); idle(); pump(.15)
            assert probe(gba.info)['running']
            app.submit('reset'); idle(); pump(.15)
            assert not probe(gba.info)['fault']
        print('GBA_GUI_REAL_STOP_RESTART_RESET_PASS', flush=True)
        record['final'] = probe(gba.info)
        probe(lambda board: gba.screenshot(board, ROOT / 'build/gba/gui_mario.png'))
        app.connect(); idle()
        assert not app.connected
        (ROOT / 'build/gba/gui_board_result.json').write_text(json.dumps(record, indent=2))
        print('GBA_GUI_BOARD_PASS', json.dumps(record), flush=True)
    finally:
        app.release_all()
        app.worker.stop.set(); app.worker.join(3); root.destroy()


if __name__ == '__main__':
    main()
