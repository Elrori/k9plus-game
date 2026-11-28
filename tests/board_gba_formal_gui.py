"""Explicit real Tk/worker/UDP native GBA pause/resume acceptance.

Uses only the original K9 save diagnostic already prepared on the SD card.
Opening its menu flushes that diagnostic's ordinary FAT save file.
This is an event-loop/worker integration test, not mouse/visual certification.
"""
import json
from pathlib import Path
import sys
import time
import tkinter as tk
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
sys.path.insert(0,str(ROOT/'tests'))
import gba
from k9gui import K9App
from board_gba_native import mailbox,wait_saved


def main():
    root=tk.Tk();app=K9App(root);failures=[];result={}
    modal=patch('k9gui.messagebox.showerror',side_effect=lambda title,message,**kw:failures.append(message))
    modal.start()
    root.report_callback_exception=lambda exc,value,tb:failures.append(str(value))
    def pump(seconds):
        end=time.monotonic()+seconds
        while time.monotonic()<end:root.update();time.sleep(.01)
        if failures:raise RuntimeError(failures)
    def idle():
        end=time.monotonic()+190
        while app.pending or app.busy:
            pump(.03)
            if time.monotonic()>end:raise RuntimeError(app.task.get())
        if app.task.get()=='操作失败，见提示':raise RuntimeError(app.log.get('1.0','end'))
    def probe(fn):
        original=app.worker.execute
        def execute(action,data):
            if action=='acceptance_probe':result['probe']=fn(app.worker.board)
            else:original(action,data)
        app.worker.execute=execute
        app.submit('acceptance_probe');idle();app.worker.execute=original
        return result.pop('probe')
    try:
        app.connect();idle()
        if not app.native_gba:raise RuntimeError('Four-system firmware required')
        index=next(i for i,name,kind,size in app.games if name=='K9 Save CPU Diagnostic.gba')
        app.submit('start',index);idle();pump(2)
        if not app.gba_mode:raise RuntimeError('GUI did not refresh core after SELECT')
        if any(str(b['state'])!='normal' for b in app.sd_buttons):raise RuntimeError('Native SD management disabled')
        # Dispatch through the toplevel binding with focus in the search box.
        # This catches Escape regressions outside the controller canvas.
        root.focus_force();app.filter_entry.focus_set();pump(.05)
        root.event_generate('<Escape>',when='tail');pump(.05);idle()
        probe(wait_saved);before=probe(mailbox);pump(.25)
        if probe(mailbox)!=before:raise RuntimeError('ESC did not freeze cartridge')
        app.submit('resume');idle();pump(.25)
        root.event_generate('<Escape>',when='tail');pump(.05);idle();probe(wait_saved)
        after=probe(mailbox)
        if after['boots']!=before['boots'] or after['frames']==before['frames']:
            raise RuntimeError('GUI resume reset or failed to resume')
        result.update(before=before,after=after,status=probe(gba.info),games=len(app.games))
        root.event_generate('<F5>',when='tail');pump(.05);idle()
        app.submit('resume');idle();pump(.8)
        root.event_generate('<Escape>',when='tail');pump(.05);idle();probe(wait_saved)
        reset=probe(mailbox)
        if reset['boots']!=(after['boots']+1)%256 or reset['presses']!=after['presses']:
            raise RuntimeError('GUI F5 did not reset while retaining battery RAM')
        result['f5_after']=reset
        app.connect();idle()
        (ROOT/'build/gba/native_acceptance/gui.json').write_text(json.dumps(result,indent=2)+'\n')
        print('GBA_FORMAL_GUI_EVENT_WORKER_PASS',json.dumps(result),flush=True)
    finally:
        app.release_all();app.worker.stop.set();app.worker.join(5);root.destroy();modal.stop()


if __name__=='__main__':main()
