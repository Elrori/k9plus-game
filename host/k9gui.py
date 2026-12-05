#!/usr/bin/env python3
"""K9+ desktop ROM manager and keyboard pad (Tk + pyserial for USB).

All socket I/O belongs to one worker. In particular, PAD never races a sector
reply from a second socket; transfers release the pad and suspend input.
Tk widgets are only read/updated by the Tk main thread.
"""
from __future__ import annotations

import contextlib
import pathlib
import queue
import struct
import threading
import time
from types import SimpleNamespace
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import k9game as k


class EventLog:
    def __init__(self, events):
        self.events = events
        self.pending = ""

    def write(self, value):
        self.pending += value.replace("\r", "\n")
        while "\n" in self.pending:
            line, self.pending = self.pending.split("\n", 1)
            if line.strip():
                self.events.put(("log", line))
        return len(value)

    def flush(self):
        if self.pending.strip():
            self.events.put(("log", self.pending))
        self.pending = ""


class BoardWorker(threading.Thread):
    def __init__(self, events):
        super().__init__(name="K9 transport", daemon=True)
        self.events = events
        self.tasks = queue.Queue()
        self.stop = threading.Event()
        self.board = None
        self.lock = threading.Lock()
        self.joy = 0
        self.pad_active = False
        self.gba_mode = False
        self.native_gba = False
        self.gba_indices = set()

    def set_pad(self, joy, active):
        with self.lock:
            self.joy, self.pad_active = joy, active

    def progress(self, label):
        def update(done, total):
            self.events.put(("progress", (label, done, total)))
        return update

    def refresh(self, reload=False):
        _, raw = self.board.request(k.CMD_PING)
        status = k.Status.parse(raw)
        self.gba_mode = raw[12:16] == b'4GBA'
        self.native_gba = raw[46:48] == b'G4'
        if reload and (not self.gba_mode or self.native_gba):
            self.board.lib_reload()
            _, raw = self.board.request(k.CMD_PING)
            status = k.Status.parse(raw)
        self.gba_indices.clear()
        self.events.put(("native_gba", self.native_gba))
        self.events.put(("firmware", self.gba_mode))
        if self.gba_mode and not self.native_gba:
            self.events.put(("library", ([], "GBA：本地≤7.5 MiB；SD /rom 只读缓存≤32 MiB（需新版固件）；存档未持久化")))
            self.events.put(("status", status))
            return
        games = []
        if raw[44] & 2:
            vol, directory = k.native_volume(self.board)
            entries = [e for e in vol.entries(directory) if not e.is_dir and
                       not e.slot.entry[11] & 6 and e.size >= 16 and
                       pathlib.Path(e.name).suffix.lower() in (((".nes", ".gb", ".gbc", ".gba", ".sfc", ".smc") if raw[44]&4 else (".nes", ".gb", ".gbc", ".gba")) if self.native_gba else (".nes", ".gb", ".gbc"))]
            if raw[44]&4:
                entries.sort(key=lambda e: pathlib.Path(e.name).suffix.lower() in (".sfc", ".smc"))
            for index, entry in enumerate(entries[:512]):
                games.append((index, entry.name, pathlib.Path(entry.name).suffix[1:].upper(), entry.size))
            gba_entries=[] if self.native_gba else [e for e in vol.entries(directory) if not e.is_dir and e.name.lower().endswith('.gba')]
            games.extend((512+n,e.name,'GBA',e.size) for n,e in enumerate(gba_entries))
            self.gba_indices.update(512+n for n in range(len(gba_entries)))
            mode = "原始文件 /rom"
        elif status.lib_valid:
            base = struct.unpack_from("<I", raw, 40)[0]
            header = self.board.sd_read(base)
            if header[:8] != k.LIB_MAGIC:
                raise k.K9Error("游戏库头无效，请刷新或重新插入 SD 卡")
            count, directory = struct.unpack_from("<II", header, 12)
            if count > 65535:
                raise k.K9Error("游戏库条目数异常")
            for sector in range(-(-count // 8)):
                data = self.board.sd_read(base + directory + sector)
                for n in range(min(8, count - sector * 8)):
                    record = data[n * 64:(n + 1) * 64]
                    name = record[:48].split(b"\0", 1)[0].decode("ascii", "replace")
                    kind = {0: "NES", 1: "NES", 2: "GB", 3: "GBC"}.get(record[60], "?")
                    games.append((sector * 8 + n, name, kind, struct.unpack_from("<I", record, 52)[0]))
            mode = "旧版 K9NES.LIB（导入后使用 /rom）"
        else:
            mode = "尚无游戏目录，导入时自动创建 /rom"
        self.events.put(("library", (games, mode)))
        self.events.put(("status", status))

    def execute(self, action, data):
        if action == "firmware":
            import firmware
            if self.board is None:
                self.board = k.K9Game(bind=data['bind'] or None, ip=data['ip'] or None)
            try:
                options = dict(progress=lambda label, done, total: self.events.put(("progress", (label, done, total))),
                               log=lambda line: self.events.put(("log", line)))
                if data['kind'] == 'file':
                    output = firmware.deploy_file(self.board, data['path'], data['slot'], data['sha'], **options)
                else:
                    output = firmware.deploy(self.board, manifest=data['path'], **options)
                self.events.put(("connected", (self.board.bind, self.board.target[0])))
                self.refresh()
                self.events.put(("firmware_complete", str(output)))
            except Exception:
                self.board.close(); self.board = None
                self.events.put(("disconnected", None))
                raise
            return
        if action == "connect":
            if self.board:
                self.board.close()
            self.board = None
            board = k.K9Game(bind=data[0] or None, ip=data[1] or None)
            try:
                board.status()
            except Exception:
                board.close()
                raise
            self.board = board
            self.events.put(("connected", (board.bind, board.target[0])))
            self.refresh()
            return
        if action == "disconnect":
            if self.board:
                self.board.pad(0)
                self.board.close()
                self.board = None
            self.events.put(("disconnected", None))
            return
        if self.board is None:
            raise k.K9Error("请先连接设备")
        if action == "refresh":
            self.refresh(reload=True)
        elif action == "gba_load":
            if not self.gba_mode:
                raise k.K9Error("请先通过 JTAG 加载实验版 GBA 位流")
            import gba
            gba.load(self.board, pathlib.Path(data), verify=True)
            self.events.put(("play", None))
        elif action == "gba_sd_list":
            import gba
            self.events.put(("gba_sd_games",gba.sd_games(self.board)))
        elif action == "gba_sd_load":
            import gba
            gba.load_sd(self.board,data)
            self.events.put(("play",None))
        elif self.gba_mode and not self.native_gba and action in ("upload", "delete", "start", "settings"):
            raise k.K9Error("GBA 实验固件仅只读访问 SD，请切回 NES / GB 固件后增删卡内游戏")
        elif action == "upload":
            paths, replace, verify = data
            args = SimpleNamespace(roms=paths, replace=replace, verify=verify, raw=False, legacy=False)
            k.cmd_sd_write(self.board, args)
            self.refresh()
        elif action == "delete":
            k.cmd_sd_delete(self.board, SimpleNamespace(names=data))
            self.refresh()
        elif action == "start":
            if data in self.gba_indices:
                raise k.K9Error("GBA 游戏需先通过 JTAG 切换 GBA 固件，再使用 SD 加载入口")
            self.board.send(k.CMD_SELECT, data)
            deadline = time.monotonic() + 180
            while time.monotonic() < deadline:
                try:
                    status = self.board.status()
                except k.K9Error:
                    continue  # Flash reconfiguration briefly resets the transport.
                self.events.put(("status", status))
                if status.load_error:
                    raise k.K9Error("游戏加载失败：ROM 损坏、超出容量或不受核心支持")
                if status.current_game == data and status.loader_done and status.state == 2:
                    self.refresh_firmware()
                    self.events.put(("play", None))
                    return
                time.sleep(0.08)
            raise k.K9Error("游戏启动超时，请刷新状态检查板卡")
        elif action == "menu":
            self.board.send(k.CMD_MENU, 1)
        elif action == "resume":
            if self.gba_mode and not self.native_gba:
                result, _ = self.board.request(k.CMD_LOAD_END)
                if result: raise k.K9Error("请先加载 GBA 游戏")
            else: self.board.request(k.CMD_MENU, 0)
            self.events.put(("play", None))
        elif action == "reset":
            if self.gba_mode and not self.native_gba:
                self.board.request(k.CMD_MENU, 1); time.sleep(0.05)
                result, _ = self.board.request(k.CMD_LOAD_END)
                if result: raise k.K9Error("Load a GBA game first")
            else: self.board.request(k.CMD_RESET)
        elif action == "settings":
            self.board.request(k.CMD_SETTINGS, data)
        elif action == "screenshot":
            if self.gba_mode:
                import gba
                gba.screenshot(self.board, pathlib.Path(data))
            else: k.cmd_screenshot(self.board, SimpleNamespace(output=data))
            self.events.put(("log", f"截图已保存：{data}"))

    def refresh_firmware(self):
        _, raw = self.board.request(k.CMD_PING)
        self.gba_mode = raw[12:16] == b'4GBA'
        self.native_gba = raw[46:48] == b'G4'
        self.events.put(("native_gba", self.native_gba))
        self.events.put(("firmware", self.gba_mode))

    def run(self):
        last_pad, last_status = 0.0, 0.0
        log = EventLog(self.events)
        while not self.stop.is_set():
            try:
                task = self.tasks.get(timeout=0.008)
            except queue.Empty:
                task = None
            if task:
                action, data = task
                self.events.put(("busy", action))
                original_progress = k.progress_bar
                try:
                    if self.board:
                        self.board.pad(0)
                    k.progress_bar = self.progress
                    with contextlib.redirect_stdout(log):
                        self.execute(action, data)
                    self.events.put(("done", action))
                except Exception as exc:
                    self.events.put(("error", str(exc)))
                finally:
                    k.progress_bar = original_progress
                    log.flush()
                    self.events.put(("idle", None))
                    last_status = time.monotonic()
            now = time.monotonic()
            if self.board and now - last_pad >= 0.016:
                with self.lock:
                    joy = self.joy if self.pad_active else 0
                try:
                    self.board.pad(joy)
                except OSError as exc:
                    self.events.put(("log", f"手柄发送失败：{exc}"))
                    self.board.close(); self.board = None
                    self.events.put(("disconnected", None))
                last_pad = now
            if self.board and now - last_status >= 3:
                try:
                    self.events.put(("status", self.board.status()))
                    if self.gba_mode and self.native_gba:
                        import gba
                        self.events.put(("save_status", gba.info(self.board)))
                except (k.K9Error, OSError) as exc:
                    self.events.put(("log", f"状态暂不可用：{exc}"))
                last_status = now
        if self.board:
            try:
                self.board.pad(0)
            finally:
                self.board.close()


class K9App:
    BG = "#f3f5f9"
    INK = "#182334"
    BLUE = "#2469df"

    def __init__(self, root):
        self.root = root
        root.title("K9+ 游戏中心 · NES / GB / GBC / GBA")
        root.geometry("1080x760")
        root.minsize(900, 650)
        root.configure(background=self.BG)
        self.events = queue.Queue()
        self.worker = BoardWorker(self.events)
        self.connected = False
        self.busy = False
        self.pending = False
        self.games = []
        self.native = False
        self.gba_mode = False
        self.native_gba = False
        self.held = set()
        self.mouse_joy = 0
        self.closing = False
        self.buttons = []
        self.bind_ip = tk.StringVar(value=k.guess_bind_address())
        self.target_ip = tk.StringVar(value="auto")
        self.filter = tk.StringVar()
        self.verify = tk.BooleanVar(value=True)
        self.replace = tk.BooleanVar(value=False)
        self.pad_enabled = tk.BooleanVar(value=True)
        self.info = tk.StringVar(value="尚未连接 · 请确认板卡已上电、ESP32 USB 已连接")
        self.task = tk.StringVar(value="就绪")
        self.mode = tk.StringVar(value="将 .nes / .gb / .gbc / .gba / .sfc / .smc 原始文件放进 FAT32 卡的 rom 文件夹即可")
        self.pad_label = tk.StringVar(value="点击手柄区域，启用键盘输入")
        self._build()
        self.gba_button = self._button(self.pad.master, "GBA · 加载本地游戏（JTAG 固件）", self.load_gba)
        self.gba_button.pack(fill="x", pady=4)
        self.gba_sd_button = self._button(self.pad.master, "GBA · 从 SD /rom 加载", self.load_gba_sd)
        self.gba_sd_button.pack(fill="x", pady=4)
        self._controls()
        self.filter.trace_add("write", lambda *_: self._populate())
        root.protocol("WM_DELETE_WINDOW", self.close)
        self.worker.start()
        root.after(40, self._events)

    def _button(self, parent, text, command, **kw):
        b = ttk.Button(parent, text=text, command=command, **kw)
        self.buttons.append(b)
        return b

    def _build(self):
        style = ttk.Style()
        style.theme_use("clam")
        style.configure("TFrame", background=self.BG)
        style.configure("TLabel", background=self.BG, foreground=self.INK, font=("Microsoft YaHei UI", 10))
        style.configure("TButton", font=("Microsoft YaHei UI", 10), padding=(10, 6))
        style.configure("TCheckbutton", background=self.BG, font=("Microsoft YaHei UI", 9))
        style.configure("Treeview", font=("Microsoft YaHei UI", 10), rowheight=30, borderwidth=0)
        style.configure("Treeview.Heading", font=("Microsoft YaHei UI", 10, "bold"), padding=7)
        outer = ttk.Frame(self.root, padding=20); outer.pack(fill="both", expand=True)
        header = ttk.Frame(outer); header.pack(fill="x")
        ttk.Label(header, text="K9+ 游戏中心", font=("Microsoft YaHei UI", 21, "bold")).pack(side="left")
        ttk.Label(header, text="NES  /  GB  /  GBC  /  GBA", foreground="#69778a").pack(side="left", padx=20, pady=(10, 0))
        connection = ttk.Frame(outer); connection.pack(fill="x", pady=(16, 8))
        ttk.Label(connection, text="备用网卡").pack(side="left")
        self.bind_entry = ttk.Entry(connection, textvariable=self.bind_ip, width=18); self.bind_entry.pack(side="left", padx=(8, 16))
        ttk.Label(connection, text="USB 端口 / IP").pack(side="left")
        self.target_entry = ttk.Entry(connection, textvariable=self.target_ip, width=18); self.target_entry.pack(side="left", padx=8)
        self.connect_button = ttk.Button(connection, text="连接设备", command=self.connect); self.connect_button.pack(side="left", padx=8)
        self._button(connection, "刷新列表", lambda: self.submit("refresh")).pack(side="right")
        self.flash_button = self._button(connection, "固化 FPGA…", self.flash_dialog)
        self.flash_button.pack(side="right", padx=8)
        ttk.Label(outer, textvariable=self.info, foreground="#526278").pack(anchor="w", pady=(0, 14))
        body = ttk.Frame(outer); body.pack(fill="both", expand=True)
        left = ttk.Frame(body); left.pack(side="left", fill="both", expand=True, padx=(0, 18))
        right = ttk.Frame(body, width=292); right.pack(side="right", fill="y"); right.pack_propagate(False)
        search = ttk.Frame(left); search.pack(fill="x", pady=(0, 8))
        ttk.Label(search, text="SD 卡游戏", font=("Microsoft YaHei UI", 12, "bold")).pack(side="left")
        self.filter_entry = ttk.Entry(search, textvariable=self.filter, width=25)
        self.filter_entry.pack(side="right")
        ttk.Label(search, text="搜索  ").pack(side="right")
        table = ttk.Frame(left); table.pack(fill="both", expand=True)
        self.tree = ttk.Treeview(table, columns=("name", "kind", "size"), show="headings", selectmode="extended")
        for key, text, width in (("name", "游戏名称", 330), ("kind", "平台", 55), ("size", "大小", 85)):
            self.tree.heading(key, text=text); self.tree.column(key, width=width, minwidth=45, stretch=key == "name")
        scroll = ttk.Scrollbar(table, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=scroll.set)
        self.tree.pack(side="left", fill="both", expand=True); scroll.pack(side="right", fill="y")
        self.tree.bind("<Double-1>", lambda _: self.start_game())
        ttk.Label(left, textvariable=self.mode, wraplength=580, foreground="#69778a", font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=8)
        actions = ttk.Frame(left); actions.pack(fill="x")
        sd_begin = len(self.buttons)
        self._button(actions, "＋ 导入文件", self.import_files).pack(side="left", padx=(0, 6))
        self._button(actions, "导入文件夹", self.import_folder).pack(side="left", padx=(0, 6))
        self._button(actions, "删除所选", self.delete_games).pack(side="left")
        self._button(actions, "▶ 启动", self.start_game).pack(side="right")
        self.sd_buttons = self.buttons[sd_begin:]
        options = ttk.Frame(left); options.pack(fill="x", pady=8)
        ttk.Checkbutton(options, text="写后读回校验", variable=self.verify).pack(side="left")
        ttk.Checkbutton(options, text="允许替换同名文件", variable=self.replace).pack(side="left", padx=16)
        ttk.Label(right, text="USB 键盘手柄", font=("Microsoft YaHei UI", 12, "bold")).pack(anchor="w", pady=(0, 8))
        self.pad = tk.Canvas(right, width=288, height=182, background="#17253c", highlightthickness=3, highlightbackground="#d7deea", highlightcolor=self.BLUE, takefocus=True)
        self.pad.pack(fill="x")
        self.pad.create_text(144, 22, text="K9+  CONTROLLER", fill="#b8c8e0", font=("Segoe UI", 10, "bold"))
        self.pad_shapes = {}
        specs = [("↑", (53, 46, 87, 78), k.BTN_UP), ("↓", (53, 112, 87, 144), k.BTN_DOWN),
                 ("←", (19, 79, 53, 111), k.BTN_LEFT), ("→", (87, 79, 121, 111), k.BTN_RIGHT),
                 ("B", (182, 93, 221, 132), k.BTN_B), ("A", (231, 65, 270, 104), k.BTN_A),
                 ("SELECT", (122, 147, 185, 171), k.BTN_SELECT), ("START", (196, 147, 259, 171), k.BTN_START),
                 ("L", (15, 12, 55, 37), 0x400), ("R", (238, 12, 278, 37), 0x800)]
        for label, box, bit in specs:
            shape = self.pad.create_oval(*box, fill="#354c6c", outline="") if label in ("A", "B") else self.pad.create_rectangle(*box, fill="#354c6c", outline="")
            self.pad.create_text((box[0]+box[2])/2, (box[1]+box[3])/2, text=label, fill="white", font=("Segoe UI", 8 if len(label)>1 else 13, "bold"))
            self.pad_shapes[bit] = (shape, box)
        self.pad.bind("<ButtonPress-1>", self.mouse_press)
        self.pad.bind("<ButtonRelease-1>", lambda _: self.release_mouse())
        self.root.bind("<ButtonRelease-1>", lambda _: self.release_mouse(), add="+")
        self.pad.bind("<KeyPress>", self.key_press); self.pad.bind("<KeyRelease>", self.key_release)
        # ESC remains reachable while browsing the library or editing search,
        # not only when the keyboard-pad canvas owns focus.
        self.root.bind("<Escape>", self.key_press, add="+")
        self.root.bind("<F5>", self.key_press, add="+")
        self.pad.bind("<FocusOut>", lambda _: self.release_all())
        self.pad.bind("<FocusIn>", lambda _: self.update_pad())
        ttk.Label(right, textvariable=self.pad_label, wraplength=285, foreground=self.BLUE, font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=8)
        ttk.Checkbutton(right, text="启用键盘手柄（仅区域获得焦点时）", variable=self.pad_enabled, command=self.update_pad).pack(anchor="w")
        ttk.Label(right, text="方向键：十字键    X / Z：A / B\nQ / E：GBA L / R   S / A：NES 连发\nEnter：START    空格 / 右 Shift：SELECT\nEsc：菜单（正式固件暂停续玩）  F5：复位\n先在游戏内保存并完成全部确认，再按 Esc\n等待 SD 同步后断电；Esc 不是即时存档。\n宝可梦的“电池耗尽”是时钟提示，不等于坏档。\n旧实验固件仅停止/重启，无持久存档。", justify="left", foreground="#526278", font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=12)
        controls = ttk.Frame(right); controls.pack(fill="x")
        self.menu_button = self._button(controls, "板上菜单", lambda: self.submit("menu"))
        self.menu_button.pack(side="left", padx=(0, 6))
        self.resume_button = self._button(controls, "继续游戏", lambda: self.submit("resume"))
        self.resume_button.pack(side="left")
        self._button(right, "复位当前游戏", lambda: self.submit("reset")).pack(fill="x", pady=7)
        ttk.Label(right, text="管理游戏时手柄暂停发送。\n导入保留原文件；默认不覆盖同名游戏。\n中文文件名可保存，板上字库显示为 ?。", foreground="#69778a", font=("Microsoft YaHei UI", 9)).pack(anchor="w", pady=10)
        footer = ttk.Frame(outer); footer.pack(fill="x", pady=(10, 5))
        self.progress = ttk.Progressbar(footer, mode="determinate", maximum=100); self.progress.pack(side="left", fill="x", expand=True)
        ttk.Label(footer, textvariable=self.task, width=27, anchor="e").pack(side="right", padx=(12, 0))
        self.log = tk.Text(outer, height=4, background="#e9eef5", foreground="#526278", relief="flat", font=("Consolas", 9), state="disabled")
        self.log.pack(fill="x")
        self._controls()

    def _controls(self):
        disabled = self.busy or self.pending or self.closing
        for b in self.buttons:
            b.configure(state="normal" if self.connected and not disabled else "disabled")
        # A blank new board cannot accept commands until JTAG bootstrap.
        self.flash_button.configure(state="disabled" if disabled else "normal")
        if self.gba_mode and not self.native_gba:
            for b in self.sd_buttons: b.configure(state="disabled")
        if hasattr(self, "gba_button"):
            self.gba_button.configure(state="normal" if self.connected and self.gba_mode and not self.native_gba and not disabled else "disabled")
        if hasattr(self, "gba_sd_button"):
            self.gba_sd_button.configure(state="normal" if self.connected and self.gba_mode and not self.native_gba and not disabled else "disabled")
        self.menu_button.configure(text="停止 GBA" if self.gba_mode and not self.native_gba else "板上菜单 · Esc")
        self.resume_button.configure(text="重新开始" if self.gba_mode and not self.native_gba else "继续游戏")
        self.connect_button.configure(text="断开连接" if self.connected else "连接设备", state="disabled" if disabled else "normal")
        for entry in (self.bind_entry, self.target_entry):
            entry.configure(state="disabled" if self.connected or disabled else "normal")

    def submit(self, action, data=None):
        if self.busy or self.pending or self.closing:
            return
        if action not in ("connect", "firmware") and not self.connected:
            return
        self.release_all()
        self.pending = True
        self._controls()
        self.worker.tasks.put((action, data))

    def connect(self):
        if self.connected:
            self.submit("disconnect")
        else:
            self.submit("connect", (self.bind_ip.get().strip(), self.target_ip.get().strip()))

    def flash_dialog(self):
        if self.busy or self.pending or self.closing:
            return
        import firmware
        self.release_all()
        dialog = tk.Toplevel(self.root); dialog.title("选择 FPGA 固件")
        dialog.geometry("700x440"); dialog.resizable(True, True); dialog.transient(self.root)
        panel = ttk.Frame(dialog, padding=20); panel.pack(fill="both", expand=True)
        ttk.Label(panel, text="选择本地固件 · 固化到板载 Flash", font=("Microsoft YaHei UI", 15, "bold")).pack(anchor="w")
        ttk.Label(panel, text="K9+ · XC7A50T-FGG484 · 已连接 ESP32 USB，无需 Vivado", foreground="#526278").pack(anchor="w", pady=(6, 14))
        path = tk.StringVar(value=str(firmware.MANIFEST) if firmware.MANIFEST.is_file() else "")
        slot = tk.StringVar(value="NES")
        row = ttk.Frame(panel); row.pack(fill="x")
        ttk.Entry(row, textvariable=path).pack(side="left", fill="x", expand=True)
        def browse():
            selected = filedialog.askopenfilename(parent=dialog, title="选择 FPGA 固件或发布清单",
                filetypes=[("FPGA 固件 / 发布清单", "*.bit *.bin *.json"), ("BIT", "*.bit"), ("BIN", "*.bin"), ("发布清单", "*.json")])
            if selected: path.set(selected)
        ttk.Button(row, text="选择文件…", command=browse).pack(side="right", padx=(8, 0))
        row = ttk.Frame(panel); row.pack(fill="x", pady=12)
        ttk.Label(row, text="单文件写入槽：").pack(side="left")
        ttk.Combobox(row, textvariable=slot, values=("NES", "GB / GBC", "GBA", "SNES"), state="readonly", width=16).pack(side="left")
        ttk.Label(panel, text="BIT / BIN：仅更新所选核心。JSON 发布清单：更新清单中的核心。\n程序会检查型号、范围及文件完整性，备份原槽并在写后回读。\n使用与所选核心匹配的 K9+ SPI 固件；单文件完成后重新启动生效。",
                  justify="left", wraplength=650).pack(anchor="w", pady=10)
        ttk.Label(panel, text="先在游戏中保存，再返回板上菜单。烧录期间请勿断电或拔线。\n备份保存到当前用户的 LocalAppData / K9GameCenter / firmware_backups。",
                  justify="left", foreground="#80510b", wraplength=650).pack(anchor="w", pady=8)
        def start():
            selected = pathlib.Path(path.get().strip())
            data = dict(bind=self.bind_ip.get().strip(), ip=self.target_ip.get().strip(), path=str(selected))
            try:
                if selected.suffix.lower() == '.json':
                    release, images = firmware.load_release(selected)
                    data['kind'] = 'release'
                    summary = release['name'] + "\n" + "\n".join(f"{n.upper()}  {v['build']}" for n, v in images.items())
                else:
                    name = {"NES": "nes", "GB / GBC": "gb", "GBA": "gba", "SNES": "snes"}[slot.get()]
                    image = firmware.load_image(selected, name)
                    data.update(kind='file', slot=name, sha=image['source_sha256'])
                    summary = f"{selected.name}\n{slot.get()} 槽 · {len(image['bin_data']) / 1048576:.2f} MiB\nSHA256 {image['source_sha256'][:16]}…"
            except (OSError, ValueError, KeyError) as exc:
                messagebox.showerror("固件文件无效", str(exc), parent=dialog); return
            if not messagebox.askyesno("确认固化 FPGA", summary + "\n\n确认游戏已保存并停在板上菜单？将备份并更新上述固件。", icon="warning", parent=dialog): return
            dialog.destroy(); self.submit("firmware", data)
        row = ttk.Frame(panel); row.pack(side="bottom", fill="x")
        ttk.Button(row, text="取消", command=dialog.destroy).pack(side="right")
        ttk.Button(row, text="开始固化", command=start).pack(side="right", padx=10)
        dialog.grab_set()

    def _populate(self):
        selected = set(self.tree.selection())
        self.tree.delete(*self.tree.get_children())
        needle = self.filter.get().casefold()
        for index, name, kind, size in self.games:
            if needle not in name.casefold():
                continue
            formatted = f"{size / 1048576:.2f} MB" if size >= 1048576 else f"{size / 1024:.1f} KB"
            self.tree.insert("", "end", iid=str(index), values=(name, kind, formatted))
        self.tree.selection_set(*(i for i in selected if self.tree.exists(i)))

    def start_game(self):
        selected = self.tree.selection()
        if len(selected) != 1:
            if not self.busy:
                messagebox.showinfo("启动游戏", "请选择一个游戏，或双击游戏名称。", parent=self.root)
            return
        if not self.native_gba and next((kind for index,_,kind,_ in self.games if index==int(selected[0])),None)=='GBA':
            messagebox.showinfo("GBA 启动", "文件已在 SD 卡中。请先通过 JTAG 切换 GBA 固件，再点击‘从 SD /rom 加载’。",parent=self.root)
            return
        self.submit("start", int(selected[0]))

    def import_files(self):
        if self.gba_mode and not self.native_gba:
            self.load_gba(); return
        paths = filedialog.askopenfilenames(parent=self.root, title="选择游戏文件", filetypes=[("游戏 ROM", "*.nes *.gb *.gbc *.gba *.sfc *.smc"), ("所有文件", "*.*")])
        if paths:
            self._upload(list(paths))

    def import_folder(self):
        path = filedialog.askdirectory(parent=self.root, title="选择游戏文件夹（包含子目录）")
        if path:
            self._upload([path])

    def load_gba(self):
        path = filedialog.askopenfilename(parent=self.root, title="GBA ROM (resident <=7.5 MiB)",
                                         filetypes=[("GBA ROM", "*.gba")])
        if path: self.submit("gba_load", path)

    def load_gba_sd(self):
        if messagebox.askokcancel("SD GBA 游戏", "将停止当前游戏，并只读扫描 SD 卡 /rom 中的 .gba 文件。\n游戏存档仍未持久化，当前进度会丢失。", parent=self.root):
            self.submit("gba_sd_list")

    def choose_gba_sd(self, games):
        if not games:
            messagebox.showinfo("SD GBA 游戏", "没有找到 /rom/*.gba，请先在电脑上复制原始 GBA 文件。", parent=self.root)
            return
        dialog=tk.Toplevel(self.root);dialog.title("选择 SD 卡 GBA 游戏 · 只读缓存")
        dialog.geometry("620x350");dialog.transient(self.root)
        ttk.Label(dialog,text="运行时 FPGA 自主读取 SD；≤32 MiB，当前存档不持久化",padding=12).pack(anchor="w")
        items=ttk.Treeview(dialog,columns=("name","size"),show="headings",selectmode="browse")
        items.heading("name",text="游戏名称");items.heading("size",text="大小")
        items.column("name",width=440);items.column("size",width=100)
        for n,(name,size) in enumerate(games):items.insert("","end",iid=str(n),values=(name,f"{size/1048576:.2f} MiB"))
        items.pack(fill="both",expand=True,padx=12)
        def start(_=None):
            selected=items.selection()
            if selected:
                name=games[int(selected[0])][0];dialog.destroy();self.submit("gba_sd_load",name)
        items.bind("<Double-1>",start)
        ttk.Button(dialog,text="启动所选",command=start).pack(pady=10)
        items.selection_set("0");dialog.grab_set()

    def _upload(self, paths):
        if not self.native and self.games:
            if not messagebox.askokcancel("切换到原始文件模式", "检测到旧版 K9NES.LIB。\n导入后菜单显示 /rom 中的游戏，旧库仍保留但不会与 /rom 合并显示。\n若要保留旧库游戏在菜单中，请一并导入其原始 ROM。", parent=self.root):
                return
        if self.replace.get() and not messagebox.askyesno("确认替换", "允许替换 /rom 中的同名游戏文件？其他游戏不会删除。", parent=self.root):
            return
        self.submit("upload", (paths, self.replace.get(), self.verify.get()))

    def delete_games(self):
        if not self.native:
            messagebox.showinfo("删除游戏", "旧合并库不支持单文件删除，请先切换到 /rom 原始文件模式。", parent=self.root)
            return
        selected = {int(i) for i in self.tree.selection()}
        names = [name for index, name, _, _ in self.games if index in selected]
        if not names:
            return
        preview = "\n".join(names[:8]) + ("\n…" if len(names) > 8 else "")
        if messagebox.askyesno("确认删除", f"从 SD 卡 /rom 永久删除 {len(names)} 个游戏？\n\n{preview}\n\n不会删除电脑上的源文件。", icon="warning", parent=self.root):
            self.submit("delete", names)

    def update_pad(self):
        joy = self.mouse_joy
        for key in self.held:
            joy |= k.KEYMAP.get(key, 0)
            if self.gba_mode: joy |= {"q":0x400,"Q":0x400,"e":0x800,"E":0x800}.get(key, 0)
        active = (self.connected and not self.busy and not self.pending and not self.closing
                  and self.pad_enabled.get() and self.root.focus_get() == self.pad)
        self.worker.set_pad(joy if active else 0, active)
        for bit, (shape, _) in self.pad_shapes.items():
            self.pad.itemconfigure(shape, fill=self.BLUE if active and joy & bit else "#354c6c")
        self.pad_label.set(f"键盘手柄已接管 · 按键 {joy:03X}" if active else "管理中暂停输入" if self.busy else "点击手柄区域，启用键盘输入")

    def key_press(self, event):
        if event.keysym in ("Escape", "F5"):
            self.release_all()
            self.submit("menu" if event.keysym == "Escape" else "reset")
        else:
            self.held.add(event.keysym); self.update_pad()
        return "break"

    def key_release(self, event):
        self.held.discard(event.keysym); self.update_pad()
        return "break"

    def mouse_press(self, event):
        self.pad.focus_set()
        self.mouse_joy = 0
        for bit, (_, box) in self.pad_shapes.items():
            if box[0] <= event.x <= box[2] and box[1] <= event.y <= box[3]:
                self.mouse_joy |= bit
        self.update_pad()

    def release_mouse(self):
        self.mouse_joy = 0; self.update_pad()

    def release_all(self):
        self.held.clear(); self.mouse_joy = 0; self.update_pad()

    def append_log(self, text):
        self.log.configure(state="normal")
        self.log.insert("end", time.strftime("%H:%M:%S  ") + text + "\n")
        if int(self.log.index("end-1c").split(".")[0]) > 300:
            self.log.delete("1.0", "50.0")
        self.log.see("end"); self.log.configure(state="disabled")

    def _events(self):
        for _ in range(300):
            try:
                event, value = self.events.get_nowait()
            except queue.Empty:
                break
            if event == "busy":
                self.busy = True; self.pending = False; self.progress["value"] = 0
                self.task.set({"firmware": "固化 FPGA · 请勿断电…", "upload": "正在导入游戏…", "gba_load": "正在上传 GBA 并校验…", "gba_sd_list": "正在只读扫描 SD 游戏…", "gba_sd_load": "正在校验 SD ROM 与缓存映射…", "delete": "正在删除…", "connect": "正在连接…", "start": "正在加载游戏…"}.get(value, "正在处理…"))
                self.release_all(); self._controls()
            elif event == "idle":
                self.busy = False; self.pending = False; self.update_pad(); self._controls()
            elif event == "connected":
                self.connected = True; self.bind_ip.set(value[0]); self.append_log(f"已连接 {value[1]}，本机 {value[0]}")
            elif event == "disconnected":
                self.connected = False; self.games = []; self._populate(); self.info.set("已断开连接"); self._controls()
            elif event == "firmware":
                self.gba_mode = value
                self._controls()
            elif event == "native_gba":
                self.native_gba = value
                self._controls()
            elif event == "library":
                self.games, mode = value; self.native = mode.startswith("原始")
                self.mode.set(f"{len(self.games)} 个游戏 · {mode}"); self._populate()
            elif event == "status":
                if self.gba_mode and not self.native_gba:
                    self.info.set(f"● GBA 实验固件 · {'运行中' if value.state == 2 else '已停止 / 等待游戏'} · SD 只读 / 板载 Flash 不访问 · 构建 {value.build_id:08X}")
                else:
                    self.info.set(f"{'● 已连接' if self.connected else '未连接'}   ·   SD {'就绪' if value.sd_ready else '未就绪'}   ·   {value.game_count} 个游戏   ·   { {'menu':'菜单', 'game':'游戏运行中', 'loading':'加载中', 'boot':'启动中'}.get(k.STATE_NAMES.get(value.state), '?')}   ·   构建 {value.build_id:08X}")
            elif event == "progress":
                label, done, total = value
                self.progress["value"] = done * 100 / max(total, 1)
                self.task.set(f"{ {'write':'写入', 'verify':'校验'}.get(label, label)} {done}/{total}")
            elif event == "save_status":
                if value['save_error']:
                    self.task.set(f"存档失败 {value['save_error']} · 已暂停，请勿断电")
                elif value['save_active']:
                    self.task.set("存档写入并校验中 · 请勿断电")
                elif value['dirty']:
                    self.task.set("卡带数据尚未写入 SD · 游戏内保存完成后按 Esc 同步")
                else:
                    self.task.set(f"卡带数据已同步 SD · 第 {value['save_generation']} 版（进度须先在游戏内保存）")
            elif event == "log":
                self.append_log(value)
            elif event == "done":
                self.progress["value"] = 100; self.task.set("固化与回读校验完成" if value == "firmware" else "完成")
            elif event == "firmware_complete":
                self.append_log(f"固化通过，备份与报告：{value}")
                messagebox.showinfo("固化 FPGA 完成", f"所选固件已写入或确认一致，全槽回读校验通过。\n单文件更新请重新启动板卡后使用新固件。\n\n备份和报告：{value}", parent=self.root)
            elif event == "error":
                self.task.set("操作失败，见提示"); self.append_log(value)
                messagebox.showerror("K9+ 操作失败", value, parent=self.root)
            elif event == "play":
                self.root.after(60, self.pad.focus_set)
            elif event == "gba_sd_games":
                self.root.after(80,lambda games=value:self.choose_gba_sd(games))
        if self.closing and not self.worker.is_alive():
            self.root.destroy(); return
        self.root.after(40, self._events)

    def close(self):
        if self.closing:
            return
        if self.busy or self.pending:
            messagebox.showinfo("请等待当前操作", "为保护 SD 卡数据，请等待当前读写操作完成后再退出。", parent=self.root)
            return
        self.closing = True; self.release_all(); self._controls(); self.worker.stop.set()


def main():
    root = tk.Tk()
    K9App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
