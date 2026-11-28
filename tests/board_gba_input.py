"""Original input demo board acceptance. Volatile SDRAM/PAD only."""
import json
import pathlib
import sys
import time
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'host'))
import gba
import k9game as k

ROOT=pathlib.Path(__file__).resolve().parents[1]
def hold(board,mask,seconds):
    end=time.monotonic()+seconds
    while time.monotonic()<end:board.pad(mask);time.sleep(1/100)

def center(image):
    points=[(x,y) for y in range(12,160) for x in range(240) if image.getpixel((x,y))==(0,255,0)]
    if len(points)<200:raise RuntimeError(f'No green demo sprite: {len(points)} pixels')
    return (sum(x for x,y in points)/len(points),sum(y for x,y in points)/len(points))

def main():
    out=ROOT/'build/gba/board_input';out.mkdir(parents=True,exist_ok=True)
    board=k.K9Game();record=[]
    try:
        gba.info(board);gba.load(board,ROOT/'build/gba/input_demo/input.gba')
        time.sleep(2);before=gba.read_frame(board);before.save(out/'before.png');p0=center(before)
        hold(board,k.BTN_RIGHT,.3);hold(board,0,.1)
        after=gba.read_frame(board);after.save(out/'right.png');p1=center(after)
        if p1[0]<=p0[0]+2:raise RuntimeError(f'RIGHT did not move sprite: {p0}->{p1}')
        print('GBA_DEMO_MOVE_PASS',p0,p1,flush=True)
        bits=[k.BTN_A,k.BTN_B,k.BTN_SELECT,k.BTN_START,k.BTN_RIGHT,k.BTN_LEFT,k.BTN_UP,k.BTN_DOWN,0x800,0x400]
        for n,mask in enumerate(bits):
            hold(board,mask,.1)
            # Frame reads normally finish within the firmware 500ms PAD watchdog.
            image=gba.read_frame(board);board.pad(0);image.save(out/f'key_{n}.png')
            indicators=[image.getpixel((i*24+4,0)) for i in range(10)]
            if indicators[n]!=(255,255,255) or any(c==(255,255,255) for i,c in enumerate(indicators) if i!=n):
                raise RuntimeError(f'Key {n} mask={mask:x} indicators={indicators}')
            record.append(dict(key=n,mask=mask));print('GBA_DEMO_KEY_PASS',n,hex(mask),flush=True)
            hold(board,0,.08)
        status=gba.info(board);record.append(status);(out/'result.json').write_text(json.dumps(record,indent=2))
        print('GBA_INPUT_BOARD_PASS',status,flush=True)
    finally:board.pad(0);board.close()
if __name__=='__main__':main()
