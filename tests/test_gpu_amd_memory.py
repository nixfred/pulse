import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'collectors' / 'gpu_pulse.py'
spec = importlib.util.spec_from_file_location('gpu_pulse', SOURCE)
gpu = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gpu)

GIB = 1024 ** 3


class AmdMemoryTests(unittest.TestCase):
    def card(self, metrics_format, vram_total, vram_used, gtt_total, gtt_used):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        card = Path(root.name) / 'card1'
        device = card / 'device'
        device.mkdir(parents=True)
        values = {
            'mem_info_vram_total': vram_total, 'mem_info_vram_used': vram_used,
            'mem_info_gtt_total': gtt_total, 'mem_info_gtt_used': gtt_used,
            'gpu_busy_percent': 5,
        }
        for name, value in values.items():
            (device / name).write_text(str(value) + '\n')
        if metrics_format is not None:
            (device / 'gpu_metrics').write_bytes(struct.pack('<HBB', 264, metrics_format, 0) + bytes(16))
        return str(card)

    def test_apu_counts_carveout_plus_gtt(self):
        # ant on 2026-10-31: 2 GiB carve-out nearly full, GTT mostly free.
        sample = gpu.amd_sample(self.card(3, 2 * GIB, int(1.9 * GIB), 31 * GIB, 13 * GIB))
        self.assertTrue(sample['memUnified'])
        self.assertEqual(sample['memTotal'], 33 * GIB)
        self.assertLess(sample['memUsedPct'], 50)
        self.assertEqual(sample['vramTotal'], 2 * GIB)

    def test_older_apu_table_is_also_unified(self):
        # vic's iGPU reports gpu_metrics 2.1.
        self.assertTrue(gpu.amd_sample(self.card(2, GIB // 2, GIB // 2, 7 * GIB, 0))['memUnified'])

    def test_discrete_card_keeps_vram_only(self):
        sample = gpu.amd_sample(self.card(1, 16 * GIB, 15 * GIB, 32 * GIB, 1 * GIB))
        self.assertFalse(sample['memUnified'])
        self.assertEqual(sample['memTotal'], 16 * GIB)
        self.assertGreater(sample['memUsedPct'], 90)

    def test_missing_metrics_table_keeps_vram_only(self):
        sample = gpu.amd_sample(self.card(None, 2 * GIB, 2 * GIB, 31 * GIB, 0))
        self.assertFalse(sample['memUnified'])
        self.assertEqual(sample['memUsedPct'], 100.0)


if __name__ == '__main__':
    unittest.main()
