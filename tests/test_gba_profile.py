"""Offline counter semantics and read-only transport checks."""
from pathlib import Path
import struct
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import gba_profile as profile


def sample(seconds, cycles, stalls=0, **kwargs):
    status = dict.fromkeys(profile.COUNTERS, 0)
    status.update(build='6b0ad002', rom_crc='A4BB8693', rom_size=33554432,
                  paged=True, running=True, paused=False, fault=False,
                  profile_cycles=cycles, profile_stalls=stalls)
    status.update(kwargs)
    return dict(seconds=seconds, status=status)


class ProfileTests(unittest.TestCase):
    def test_original_profile_nominal_rate(self):
        system, core = profile.CLOCK_PROFILES['original']
        result = profile.summarize([sample(0, 0), sample(1, 68750000)], system, core)
        self.assertEqual(result['model_time_ratio_to_gba_if_only_clock_and_sd_limited'], 1)
        self.assertAlmostEqual(result['model_ppu_fps_if_only_clock_and_sd_limited'], 59.72750056960583)
        self.assertFalse(result['original_speed_certified'])

    def test_fpga_rates_exclude_host_polling_jitter(self):
        result = profile.summarize([sample(0, 0), sample(1.02, 68750000, frames=60, audio_samples=13379)],
                                   *profile.CLOCK_PROFILES['original'])
        self.assertEqual(result['fpga_elapsed_seconds'], 1)
        self.assertEqual(result['completed_ppu_frames_per_fpga_second'], 60)
        self.assertEqual(result['channel_a_requests_per_fpga_second'], 13379)
        self.assertAlmostEqual(result['completed_ppu_frames_per_second'], 60/1.02)

    def test_miss_stage_breakdown_and_wrap(self):
        first=sample(0,0,miss_profile_supported=True,profile_map=0xfffffff0,
                     profile_token=0,profile_transfer=0,profile_fill=0)
        last=sample(1,68750000,687500,miss_profile_supported=True,profile_map=16,
                    profile_token=100000,profile_transfer=500000,profile_fill=87468)
        result=profile.summarize([first,last],68750000,17187500)
        self.assertEqual(result['miss_stages']['cycles']['profile_map'],32)
        self.assertEqual(sum(result['miss_stages']['cycles'].values()),687500)
        self.assertAlmostEqual(sum(result['miss_stages']['seconds'].values()),.01)

    def test_performance_profile_budget(self):
        system, core = profile.CLOCK_PROFILES['performance']
        result = profile.summarize([sample(0, 0), sample(1, 68750000, 687500)],
                                   system_hz=system, core_hz=core)
        self.assertAlmostEqual(result['sd_pause_fraction'], .01)
        self.assertGreater(result['model_time_ratio_to_gba_if_only_clock_and_sd_limited'], 1)
        self.assertFalse(result['original_speed_certified'])

    def test_torn_stage_counter_does_not_inflate_time(self):
        first=sample(0,0,miss_profile_supported=True,profile_map=100,
                     profile_token=0,profile_transfer=0,profile_fill=0)
        last=sample(1,68750000,687500,miss_profile_supported=True,profile_map=99,
                    profile_token=100000,profile_transfer=500000,profile_fill=87468)
        result=profile.summarize([first,last],68750000,17187500)
        self.assertEqual(result['valid_seconds'],1)
        self.assertEqual(result['miss_stages']['valid_seconds'],0)
        self.assertEqual(len(result['miss_stages']['skipped_intervals']),1)
        self.assertEqual(sum(result['miss_stages']['cycles'].values()),0)

    def test_sd_fraction_and_audio_are_separate(self):
        result = profile.summarize([sample(0, 0), sample(1, 66666667, 666667,
            hits=90, misses=10, audio_samples=13300, audio_underruns=2)])
        self.assertAlmostEqual(result['sd_pause_fraction'], .01, places=6)
        self.assertEqual(result['channel_a_underruns'], 2)
        self.assertEqual(result['channel_a_sample_requests_per_second'], 13300)
        self.assertEqual(result['lower_cache_miss_fraction'], .1)
        self.assertFalse(result['original_speed_certified'])

    def test_cycle_wrap(self):
        a = 0xffffffff - 100
        b = (a + 66666667) & 0xffffffff
        result = profile.summarize([sample(0, a), sample(1, b)])
        self.assertEqual(result['deltas']['profile_cycles'], 66666667)
        self.assertEqual(result['valid_seconds'], 1)

    def test_normal_sd_paused_sample_is_not_dropped(self):
        result = profile.summarize([sample(0, 0, paused=True), sample(1, 66666667)])
        self.assertEqual(result['valid_seconds'], 1)

    def test_menu_reset_cartridge_change_and_gap_rejected(self):
        for end in (sample(1, 66666667, running=False), sample(1, 5),
                    sample(1, 66666667, rom_crc='other'), sample(70, 66666667)):
            with self.subTest(end=end):
                result = profile.summarize([sample(0, 100), end])
                self.assertEqual(result['valid_seconds'], 0)
                self.assertEqual(len(result['skipped_intervals']), 1)

    def test_only_status_command_sent(self):
        class Board:
            commands = []
            def request(self, cmd):
                self.commands.append(cmd)
                raw = bytearray(128)
                raw[0] = 1
                raw[1] = 2
                raw[12:16] = b'4GBA'
                struct.pack_into('<I', raw, 30, 0x6b0ad002)
                return 0, raw
        now = [0.0]
        def sleep(seconds):
            now[0] += seconds
        board = Board()
        samples = profile.collect(board, 2, 1, clock=lambda: now[0], sleep=sleep)
        self.assertEqual(len(samples), 3)
        self.assertEqual(board.commands, [0x70, 0x70, 0x70])


if __name__ == '__main__':
    unittest.main()
