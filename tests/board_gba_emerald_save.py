"""Back up existing SAVs without raw writes; inspect Emerald sector footers."""
import hashlib, json, struct, sys, zlib
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'host'))
import gba, k9game as k
from board_gba_native import wait_saved
SECTION_SIZES=[0xf2c]+[0xf80]*3+[0xf08]+[0xf80]*8+[0x7d0]

def inspect(raw):
    slots=[]
    for bank in range(2):
        start=bank*257*512; head=raw[start:start+512]; body=raw[start+512:start+257*512]
        valid=(head[:5]==bytes([75,57,83,50,1]) and zlib.crc32(head[:32])==struct.unpack_from('<I',head,32)[0] and zlib.crc32(body)==struct.unpack_from('<I',head,28)[0])
        sections=[]
        for n in range(32):
            block=body[n*4096:(n+1)*4096]
            sid,check,sig,counter=struct.unpack_from('<HHII',block,0xff4)
            item=dict(sector=n,id=sid,checksum=check,signature=f'{sig:08X}',counter=counter,erased=all(b==255 for b in block))
            if sid<14:
                total=sum(struct.unpack('<'+'I'*(SECTION_SIZES[sid]//4),block[:SECTION_SIZES[sid]]))&0xffffffff
                actual=((total>>16)+(total&65535))&65535
                item.update(calculated=actual,valid=sig==0x08012025 and actual==check)
            sections.append(item)
        slots.append(dict(bank=bank,valid=valid,generation=struct.unpack_from('<I',head,20)[0],body_sha256=hashlib.sha256(body).hexdigest(),sections=sections))
    return slots

def main():
    out=Path(sys.argv[1])
    if out.exists():raise RuntimeError('Refusing to overwrite earlier backup')
    board=k.K9Game()
    try:
        board.pad(0);board.send(k.CMD_MENU,1);state=wait_saved(board)
        out.mkdir(parents=True);volume,directory=k.native_volume(board);files={}
        for e in volume.entries(directory):
            if e.is_dir or e.name in ('.','..'):continue
            item=dict(size=e.size,entry=e.slot.entry.hex(),chain=volume.chain(e.cluster))
            if e.name.lower().endswith('.sav'):
                raw=volume.read_entry(e);(out/e.name).write_bytes(raw);item['sha256']=hashlib.sha256(raw).hexdigest()
                if e.name.upper()=='A4BB8693.SAV':item['snapshots']=inspect(raw)
            files[e.name]=item
        report=dict(state=state,mbr=hashlib.sha256(board.sd_read(0)).hexdigest(),files=files)
        (out/'report.json').write_text(json.dumps(report,indent=2))
        summary={n:dict(sha256=v['sha256'],snapshots=[dict(bank=s['bank'],valid=s['valid'],generation=s['generation'],valid_game_sections=sum(p.get('valid',False) for p in s['sections'])) for s in v.get('snapshots',[])]) for n,v in files.items() if n.lower().endswith('.sav')}
        print(json.dumps(dict(state=state,saves=summary)),flush=True)
    finally:board.close()

if __name__=='__main__':main()
