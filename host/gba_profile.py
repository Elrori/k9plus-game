"""Read-only GBA counters: never select, pause, reset, save, or write memory.

Run while the desired scene is already playing. Only command 0x70 is sent.
These counters measure SD pause time and channel-A consumption, not CPU IPS.
"""
import argparse
import json
from pathlib import Path
import time

import gba
import k9game

SYSTEM_HZ = 200_000_000 / 3
CORE_HZ = 50_000_000 / 3
CLOCK_PROFILES = {'legacy': (SYSTEM_HZ, CORE_HZ),
                  'performance': (68_750_000, 17_187_500),
                  'original': (68_750_000, 16_777_216)}
GBA_HZ = 16_777_216
FRAME_CYCLES = 280_896
COUNTERS = ('profile_cycles', 'profile_stalls', 'frames', 'transactions',
            'hits', 'misses', 'audio_samples', 'audio_underruns')
STAGE_COUNTERS = ('profile_map','profile_token','profile_transfer','profile_fill')


def summarize(samples, system_hz=SYSTEM_HZ, core_hz=CORE_HZ):
    totals = dict.fromkeys(COUNTERS, 0)
    elapsed = 0.0
    skipped = []
    max_interval_stall = 0.0
    stage_totals = dict.fromkeys(STAGE_COUNTERS, 0)
    stage_seconds = 0.0
    stage_skipped = []
    for first, last in zip(samples, samples[1:]):
        dt = last['seconds'] - first['seconds']
        a, b = first['status'], last['status']
        reason = None
        if not 0 < dt < 0xffffffff / system_hz:
            reason = 'nonpositive interval or possible multiple cycle-counter wraps'
        elif any(a.get(k) != b.get(k) for k in ('build', 'rom_crc', 'rom_size', 'paged')):
            reason = 'firmware or cartridge changed'
        elif not (a['running'] and b['running']) or a['fault'] or b['fault']:
            reason = 'menu/stopped/fault interval'
        else:
            delta = {k: (b[k] - a[k]) & 0xffffffff for k in COUNTERS}
            # The explicit profile selects the ungated system clock and the
            # effective core rate (after pacing, before SD/menu pauses).
            # Menu entry, F5, counter resets and unsupported firmware invalidate
            # a window. Small clock/UDP timing variation is allowed.
            observed = delta['profile_cycles'] / dt
            if not .90 * system_hz <= observed <= 1.10 * system_hz:
                reason = 'counter reset, menu overlap, unsupported counters, or clock mismatch'
            elif delta['profile_stalls'] > delta['profile_cycles']:
                reason = 'inconsistent pause/cycle counters'
            elif any(delta[k] > 4 * system_hz * dt + 4096 for k in COUNTERS):
                reason = 'counter discontinuity'
        if reason:
            skipped.append(dict(start=first['seconds'], end=last['seconds'], reason=reason))
            continue
        elapsed += dt
        for k in COUNTERS:
            totals[k] += delta[k]
        if a.get('miss_profile_supported') and b.get('miss_profile_supported'):
            stages = {k: (b[k]-a[k]) & 0xffffffff for k in STAGE_COUNTERS}
            # Live byte serialization can tear a counter at rollover. Do not
            # turn a small backwards read into billions of measured clocks.
            tolerance = max(4096, int(.01 * delta['profile_cycles']))
            if (any(v > delta['profile_cycles'] + tolerance for v in stages.values()) or
                    abs(sum(stages.values())-delta['profile_stalls']) > tolerance):
                stage_skipped.append(dict(start=first['seconds'], end=last['seconds'],
                                          reason='inconsistent live stage counters'))
            else:
                for k in STAGE_COUNTERS:
                    stage_totals[k] += stages[k]
                stage_seconds += dt
        max_interval_stall = max(max_interval_stall,
            delta['profile_stalls'] / delta['profile_cycles'])
    result = dict(valid_seconds=elapsed, skipped_intervals=skipped, deltas=totals,
                  original_speed_certified=False, system_hz_assumed=system_hz,
                  core_hz_assumed=core_hz)
    if not elapsed:
        return result
    stalls = totals['profile_stalls'] / totals['profile_cycles']
    fpga_seconds = totals['profile_cycles'] / system_hz
    requests = totals['hits'] + totals['misses']
    result.update(sd_pause_fraction=stalls,
        max_sample_interval_sd_pause_fraction=max_interval_stall,
        sd_pause_seconds=totals['profile_stalls'] / system_hz,
        sd_pause_us_per_miss=(totals['profile_stalls'] / system_hz * 1e6 / totals['misses']
                              if totals['misses'] else None),
        observed_system_hz=totals['profile_cycles'] / elapsed,
        fpga_elapsed_seconds=fpga_seconds,
        completed_ppu_frames_per_fpga_second=totals['frames'] / fpga_seconds,
        channel_a_requests_per_fpga_second=totals['audio_samples'] / fpga_seconds,
        completed_ppu_frames_per_second=totals['frames'] / elapsed,
        model_ppu_fps_if_only_clock_and_sd_limited=core_hz / FRAME_CYCLES * (1-stalls),
        model_time_ratio_to_gba_if_only_clock_and_sd_limited=core_hz / GBA_HZ * (1-stalls),
        lower_cache_miss_fraction=totals['misses'] / requests if requests else None,
        misses_per_second=totals['misses'] / elapsed,
        backend_transactions_per_second=totals['transactions'] / elapsed,
        channel_a_sample_requests_per_second=totals['audio_samples'] / elapsed,
        channel_a_underruns=totals['audio_underruns'])
    if stage_seconds or stage_skipped:
        result['miss_stages'] = dict(valid_seconds=stage_seconds, skipped_intervals=stage_skipped, cycles=stage_totals,
            seconds={k:v/system_hz for k,v in stage_totals.items()},
            notes='map includes arbitration; token includes command/first byte; transfer includes CRC/release; fill includes remaining cache response. Live counters are not atomic snapshots.')
    return result


def collect(board, seconds, interval, clock=time.monotonic, sleep=time.sleep):
    samples = []
    start = clock()
    while True:
        before = clock()
        status = gba.info(board)
        after = clock()
        samples.append(dict(seconds=(before+after)/2-start,
                            roundtrip_seconds=after-before, status=status))
        if after-start >= seconds:
            return samples
        sleep(min(interval, seconds-(after-start)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bind', help='Local Ethernet IPv4 address')
    parser.add_argument('--ip', help='Legacy UDP target; otherwise auto-detect ESP USB')
    parser.add_argument('--port', help='ESP USB port, e.g. COM7')
    parser.add_argument('--seconds', type=float, default=20)
    parser.add_argument('--interval', type=float, default=1)
    parser.add_argument('--clock-profile', choices=CLOCK_PROFILES, default='legacy',
                        help='Explicit firmware clock assumption; not inferred from build ID')
    parser.add_argument('--system-hz', type=float)
    parser.add_argument('--core-hz', type=float)
    parser.add_argument('--input', type=Path, help='Analyze an existing sample JSON without hardware')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    profile_system, profile_core = CLOCK_PROFILES[args.clock_profile]
    if args.system_hz is None:
        args.system_hz = profile_system
    if args.core_hz is None:
        args.core_hz = profile_core
    if not 1 <= args.seconds <= 600 or not .25 <= args.interval <= 5:
        parser.error('seconds must be 1..600 and interval .25..5 seconds')
    if args.system_hz <= 0 or args.core_hz <= 0:
        parser.error('clock frequencies must be positive')
    if args.input:
        samples = json.loads(args.input.read_text(encoding='utf-8'))['samples']
    else:
        board = k9game.K9Game(bind=args.bind, ip=args.ip, port=args.port)
        try:
            samples = collect(board, args.seconds, args.interval)
        finally:
            board.close()
    result = summarize(samples, args.system_hz, args.core_hz)
    result['samples'] = samples
    result['notes'] = [
        'Status reads only. No game/menu/reset/save/SD/Flash writes are sent.',
        'profile_stalls measures SD pause_request; it excludes ordinary SDRAM/CPU waits.',
        'hits/misses are for the SDRAM ROM cache after L1; neither is an L1 counter.',
        'audio counters cover channel A only, not HDMI samples or channel B.',
        'A paused sample can be a normal SD miss; running and cycle progress classify windows.',
        'Misses crossing window boundaries make per-miss latency an estimate, not a histogram.',
        'Game scene and timer rate must match for audio sample-rate comparisons.',
        'original profile uses 16,777,216 effective core cycles/s; physical source remains 17.1875 MHz.',
        'FPGA-normalized rates assume the nominal board oscillator; they are not an external frequency measurement.',
    ]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + chr(10), encoding='utf-8')
    print(json.dumps({k: v for k, v in result.items() if k != 'samples'}, indent=2))


if __name__ == '__main__':
    main()
