"""Capture short gameplay sequences on an explicitly already-running Mario.

Does not select/reset a game or issue SD/Flash writes. Optional A starts the
currently selected map level. Screenshots are evidence, not speed certification.
"""
import argparse
import json
from pathlib import Path
import sys
import time

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
import gba
import k9game as k

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--enter',action='store_true')
    parser.add_argument('--tag',default='mario_sequence')
    parser.add_argument('--seconds',type=float,default=8)
    args=parser.parse_args()
    out=ROOT/'build/gba/native_acceptance'/args.tag
    out.mkdir(parents=True,exist_ok=True)
    b=k.K9Game();samples=[]
    try:
        initial=gba.info(b)
        if not initial['running'] or initial['rom_crc']!='A44BA79F':
            raise RuntimeError('Expected the already-running test Mario')
        start=time.monotonic()
        if args.enter:
            while time.monotonic()-start<.1:
                b.pad(k.BTN_A);time.sleep(.016)
            b.pad(0)
        target=0
        while time.monotonic()-start<args.seconds:
            now=time.monotonic()-start
            if now>=target:
                frame=gba.read_frame(b)
                frame.save(out/f'{len(samples):02}.png')
                samples.append(dict(seconds=now,status=gba.info(b)))
                target+=.5
            time.sleep(.01)
        (out/'samples.json').write_text(json.dumps(samples,indent=2)+'\n')
        print('MARIO_SEQUENCE_CAPTURED',len(samples),out,flush=True)
    finally:
        b.pad(0);b.close()

if __name__=='__main__':main()
