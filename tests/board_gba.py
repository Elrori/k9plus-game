"""Explicit volatile-only GBA SDRAM acceptance test. Stops any running game.
Never sends an SD/board-Flash write or programs configuration storage.
"""
import argparse
import array
import pathlib
import struct
import sys
import time
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'host'))
import gba
import k9game as k

def memory_test(board,size):
    gba.info(board)
    board.request(0x30,1);time.sleep(.05)
    result,_=board.request(0x20,size,0,timeout=4)
    if result:raise RuntimeError('begin refused')
    # Address-dependent mixed bits; not a repeating short pattern that could
    # accidentally pass when a bank/row/address line is disconnected.
    words=array.array('I',(((i*0x9e3779b9)^(i>>7)^0xa5963c69)&0xffffffff for i in range(size//4)))
    if sys.byteorder!='little':words.byteswap()
    data=words.tobytes();start=time.monotonic()
    for off in range(0,len(data),1024):
        block=data[off:off+1024];result,payload=board.request(0x21,off,len(block),block,timeout=1)
        if result or payload!=struct.pack('<I',off+len(block)):raise RuntimeError(f'write {off:x}')
        if off%0x100000==0:print(f'BIST upload {off:06x}',flush=True)
    actual=gba.read_mem(board,0,len(data))
    if actual!=data:
        i=next(i for i,(x,y) in enumerate(zip(actual,data)) if x!=y)
        raise RuntimeError(f'BIST mismatch {i:06x}: {actual[i]:02x}!={data[i]:02x}')
    # The loader explicitly initializes EWRAM=0 and cartridge flash=erased.
    for address,expected,count in [(0x780000,0,0x40000),(0x7c0000,255,0x20000)]:
        if gba.read_mem(board,address,count)!=bytes([expected])*count:
            raise RuntimeError(f'initialization mismatch {address:x}')
    print(f'GBA_BOARD_MEMORY_PASS rom={size} ewram=262144 backup=131072 seconds={time.monotonic()-start:.2f}',flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--size',type=lambda x:int(x,0),default=0x780000)
    a=p.parse_args()
    if a.size<4 or a.size>0x780000 or a.size%4:raise ValueError('word aligned <=7.5MiB')
    b=k.K9Game()
    try:memory_test(b,a.size)
    finally:b.close()
