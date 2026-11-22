"""Try ICAPE2 warm-boot word sequences on the board (debug tool).

For each variant: JTAG-load build/k9nes.bin's .bit, leave a boot request for
game 3 on the SD library, send the raw ICAP words (CMD 0x66), wait, JTAG-load
again and look at the status.  If the warm-booted image at 0x400000 (an NES
image) ran, it consumed the request, so the JTAG-loaded image shows no game;
otherwise game 3 is running.
"""
import struct
import subprocess
import sys
import time
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import k9game as k  # noqa: E402

A = 0x400000
VARIANTS = {
    "ug470": [0xFFFFFFFF, 0xAA995566, 0x20000000, 0x30020001, A, 0x30008001, 0x0000000F, 0x20000000],
    "noops": [0xFFFFFFFF, 0xFFFFFFFF, 0xAA995566, 0x20000000, 0x20000000, 0x30020001, A,
              0x20000000, 0x20000000, 0x30008001, 0x0000000F, 0x20000000, 0x20000000],
}


def swap(w):
    out = 0
    for b in range(4):
        byte = (w >> (8 * b)) & 0xFF
        out |= int(f"{byte:08b}"[::-1], 2) << (8 * b)
    return out


def jtag():
    subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                    str(ROOT / "program.ps1")], capture_output=True, check=True)
    time.sleep(5)


def trial(name, words, bitswap):
    jtag()
    g = k.K9Game()
    _, b = g.request(k.CMD_PING)
    base = struct.unpack_from("<I", b, 40)[0]
    req = bytearray(512)
    req[0:6] = b"K9BOOT"
    req[6] = 1
    struct.pack_into("<H", req, 8, 3)
    g.sd_write_blocks([(base + 1, bytes(req))])
    ws = [swap(w) for w in words] if bitswap else words
    # the FPGA bit-swaps nothing in raw mode: send exactly what ICAPE2 gets
    g.request(0x66, len(ws), 0, b"".join(struct.pack("<I", w) for w in ws))
    g.close()
    time.sleep(12)
    jtag()
    g = k.K9Game()
    st = g.status()
    g.close()
    jumped = st.current_game != 3
    print(f"{name:8s} bitswap={bitswap}: {'JUMPED to 0x400000' if jumped else 'did not reach the image'}")
    return jumped


if __name__ == "__main__":
    for name in sys.argv[1:] or VARIANTS:
        for bs in (True, False):
            trial(name, VARIANTS[name], bs)
