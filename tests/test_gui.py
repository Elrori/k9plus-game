"""UI construction and worker safety tests; no SD/Flash mutation."""
import pathlib
import queue
import sys
import time
import tkinter as tk
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "host"))
import k9game as k
from k9gui import K9App, BoardWorker, EventLog


class FakeBoard:
    def __init__(self):
        self.pads = []
        self.closed = False

    def pad(self, joy):
        self.pads.append(joy)

    def close(self):
        self.closed = True

    def status(self):
        return None


def main():
    q = queue.Queue()
    log = EventLog(q)
    log.write("first\nsecond\rthird"); log.flush()
    assert [q.get()[1] for _ in range(3)] == ["first", "second", "third"]
    worker = BoardWorker(q)
    fake = FakeBoard(); worker.board = fake
    worker.set_pad(k.BTN_A, True)
    worker.start()
    time.sleep(0.07)
    worker.set_pad(0, False)
    time.sleep(0.04)
    worker.stop.set(); worker.join(2)
    assert not worker.is_alive() and fake.closed
    assert k.BTN_A in fake.pads and fake.pads[-1] == 0
    root = tk.Tk(); app = K9App(root); root.update()
    assert str(app.flash_button['state']) == 'normal', 'Blank boards need offline JTAG deployment entry'
    import firmware
    with patch.object(firmware, 'load_release', return_value=({'board':'Test K9+'}, {
            'nes':dict(address=0, build='00000001')})):
        app.flash_dialog(); root.update()
        dialogs = [w for w in root.winfo_children() if isinstance(w, tk.Toplevel)]
        assert len(dialogs) == 1
        assert dialogs[0].title() == '固化 FPGA · 三核一键部署'
        dialogs[0].destroy(); root.update()
    assert str(app.gba_button["state"]) == "disabled"
    assert root.bind('<Escape>'), 'ESC must work outside the pad canvas'
    assert root.bind('<F5>'), 'F5 must work outside the pad canvas'
    assert root.winfo_width() >= 900 and app.pad.winfo_height() >= 180
    app.games = [(0, "测试.nes", "NES", 16384), (2, "Color.gbc", "GBC", 2097152)]
    app._populate(); assert len(app.tree.get_children()) == 2
    app.filter.set("color"); assert app.tree.get_children() == ("2",)
    app.pending = True; app._controls()
    assert all(str(b["state"]) == "disabled" for b in app.buttons)
    app.pending = False; app.connected = True; app._controls()
    assert str(app.gba_button["state"]) == "disabled"
    app.gba_mode = True; app._controls()
    assert str(app.gba_button["state"]) == "normal"
    assert all(str(b["state"]) == "disabled" for b in app.sd_buttons)
    assert app.resume_button["text"] == "重新开始"
    app.native_gba = True; app._controls()
    assert app.resume_button["text"] == "继续游戏"
    assert all(str(b["state"]) == "normal" for b in app.sd_buttons)
    assert str(app.gba_button["state"]) == "disabled"
    save_state = dict(save_error=0, save_active=False, dirty=False, save_generation=3)
    for changes, expected in (
        ({}, "卡带数据已同步 SD · 第 3 版（进度须先在游戏内保存）"),
        ({'dirty': True}, "卡带数据尚未写入 SD · 游戏内保存完成后按 Esc 同步"),
        ({'dirty': True, 'save_active': True}, "存档写入并校验中 · 请勿断电"),
        ({'save_error': 7, 'save_active': True}, "存档失败 7 · 已暂停，请勿断电"),
    ):
        app.events.put(("save_status", save_state | changes)); app._events()
        assert app.task.get() == expected, app.task.get()
    app.release_all(); assert app.worker.joy == 0
    app.worker.stop.set(); app.worker.join(2); root.destroy()
    print("TEST_GUI_PASS")


def firmware_worker_test():
    import firmware
    worker = BoardWorker(queue.Queue()); board = FakeBoard(); board.bind = 'local'; board.target = ('board',50100)
    with patch.object(k, 'K9Game', return_value=board), patch.object(firmware, 'deploy', return_value='backup/run') as deploy, patch.object(worker, 'refresh'):
        worker.execute('firmware', ('local','board',True,'vivado.bat'))
        assert deploy.call_args.args[0] is board
        assert deploy.call_args.kwargs['bootstrap'] is True
        assert worker.board is board and not board.closed
        events = list(worker.events.queue)
        assert ('firmware_complete','backup/run') in events
        assert ('connected',('local','board')) in events
    with patch.object(firmware, 'deploy', side_effect=RuntimeError('guard failed')):
        try:
            worker.execute('firmware', ('local','board',False,'vivado.bat'))
            assert False, 'Failure must propagate'
        except RuntimeError:
            pass
        assert worker.board is None and board.closed
        assert ('disconnected',None) in list(worker.events.queue)
    print('TEST_GUI_FIRMWARE_WORKER_PASS')


def board_test():
    """Real Tk event loop + worker + UDP round trips, no SD file changes."""
    root = tk.Tk(); app = K9App(root)
    failures = []
    def report(exc, value, tb):
        failures.append(value)
    root.report_callback_exception = report
    def pump(seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            root.update(); time.sleep(0.01)
        assert not failures, failures
    def idle(timeout=15):
        deadline = time.monotonic() + timeout
        while app.pending or app.busy:
            pump(0.03)
            assert time.monotonic() < deadline, app.task.get()
        assert app.task.get() != "操作失败，见提示", app.log.get("1.0", "end")
    try:
        app.connect(); idle()
        assert app.connected and app.native and len(app.games) >= 2
        assert len(app.tree.get_children()) == len(app.games)
        print("GUI_REAL_CONNECT_LIST_PASS", flush=True)
        app.filter.set("jackal"); pump(0.1)
        assert len(app.tree.get_children()) == 1
        app.filter.set("")
        # Worker serializes PAD and status on the same Ethernet socket.
        app.worker.set_pad(k.BTN_A | k.BTN_RIGHT, True)
        pump(0.12)
        board = k.K9Game()
        try:
            assert board.status().joy1 == k.BTN_A | k.BTN_RIGHT
            app.release_all(); pump(0.1)
            assert board.status().joy1 == 0
        finally:
            board.close()
        print("GUI_REAL_PAD_READBACK_RELEASE_PASS", flush=True)
        app.submit("refresh"); idle()
        assert app.native and len(app.games) >= 2
        app.connect(); idle()
        assert not app.connected and not app.tree.get_children()
        print("GUI_REAL_REFRESH_DISCONNECT_PASS", flush=True)
    finally:
        app.worker.stop.set(); app.worker.join(3); root.destroy()


def transfer_test():
    """Explicit isolated file writes through the actual GUI task dispatcher."""
    root = tk.Tk(); app = K9App(root)
    def idle(timeout=60):
        deadline = time.monotonic() + timeout
        while app.pending or app.busy:
            root.update(); time.sleep(0.01)
            assert time.monotonic() < deadline, app.task.get()
        assert app.task.get() != "操作失败，见提示", app.log.get("1.0", "end")
    try:
        app.connect(); idle()
        before = len(app.games)
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "K9 Native Test GUI.nes"
            original = pathlib.Path(__file__).resolve().parents[1] / "build/native_acceptance/original_roms/Jackal.nes"
            path.write_bytes(original.read_bytes())
            assert all(e[1] != path.name for e in app.games), "reserved test name exists"
            app.submit("upload", ([str(path)], False, True)); idle()
            assert len(app.games) == before + 1
            index = next(e[0] for e in app.games if e[1] == path.name)
            app.submit("start", index); idle()
            app.submit("menu"); idle()
            app.submit("upload", ([str(path)], True, True)); idle()
            assert len(app.games) == before + 1
            app.submit("delete", [path.name]); idle()
            assert len(app.games) == before and all(e[1] != path.name for e in app.games)
            print("GUI_REAL_IMPORT_START_REPLACE_DELETE_PASS", flush=True)
    finally:
        app.worker.stop.set(); app.worker.join(3); root.destroy()


if __name__ == "__main__":
    if not any(flag in sys.argv for flag in ('--transfer','--board')):
        firmware_worker_test()
    transfer_test() if "--transfer" in sys.argv else board_test() if "--board" in sys.argv else main()
