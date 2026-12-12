"""Regression tests for Pulse v1.5.0 features across disk, gpu, and net collectors."""
import importlib.util
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]


def load_module(name, path, patch_nvml=False):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    if patch_nvml:
        with patch('ctypes.CDLL', side_effect=OSError('no NVML in tests')):
            spec.loader.exec_module(mod)
    else:
        spec.loader.exec_module(mod)
    return mod


disk = load_module('disk_pulse_v150_test', ROOT / 'collectors' / 'disk_pulse.py')
gpu = load_module('gpu_pulse_v150_test', ROOT / 'collectors' / 'gpu_pulse.py', patch_nvml=True)
net = load_module('net_pulse_v150_test', ROOT / 'collectors' / 'net_pulse.py')


class DiskMountHistoryTests(unittest.TestCase):
    def test_mount_samples_history_tracks_non_root_mount_and_keeps_root_compat(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            with patch.object(disk, 'STATE', state), \
                 patch.object(disk, 'FOLLOW_MOUNT', state / 'follow-mount'):
                db = disk.db_open()
                try:
                    # Insert a legacy root-only sample (before mount_samples existed).
                    now = 1_700_000_000.0
                    db.execute(
                        'INSERT INTO samples VALUES (?,?,?,?,?,?,?,?)',
                        (now - 300, 40.0, 1000.0, 500.0, 5.0, 0.0, 42.0, 'boot-a'),
                    )
                    db.commit()

                    sample_m = {
                        'ts': now - 60,
                        'filesystems': [
                            {'mount': '/', 'usedPct': 42.0, 'remote': False, 'device': 'nvme0n1'},
                            {'mount': '/home', 'usedPct': 78.5, 'remote': False, 'device': 'nvme0n1'},
                            {'mount': '/mnt/nas', 'usedPct': 91.0, 'remote': True, 'device': ''},
                        ],
                        'disks': [{'name': 'nvme0n1', 'rates': {'util': 12.0}, 'temp': 44.0}],
                        'rates': {'read': 2048.0, 'write': 1024.0},
                        'psi': {'some': {'avg10': 0.1}},
                    }
                    with patch.object(disk, 'read', return_value='boot-a'):
                        disk.record(db, sample_m)

                    # '/' keeps legacy sample + new sample.
                    root_hist = disk.history(db, 3600, now=now, mount='/')
                    self.assertEqual(root_hist['mount'], '/')
                    self.assertEqual(len(root_hist['points']), 2)
                    self.assertAlmostEqual(root_hist['points'][0][4], 40.0)
                    self.assertAlmostEqual(root_hist['points'][1][4], 42.0)

                    # '/home' uses mount_samples and leaves pre-existing bucket as None (never '/' data).
                    home_hist = disk.history(db, 3600, now=now, mount='/home')
                    self.assertEqual(home_hist['mount'], '/home')
                    self.assertIsNone(home_hist['points'][0][4])
                    self.assertAlmostEqual(home_hist['points'][1][4], 78.5)

                    # Remote mount must not be recorded in mount_samples.
                    nas_rows = db.execute("SELECT COUNT(*) FROM mount_samples WHERE mount='/mnt/nas'").fetchone()[0]
                    self.assertEqual(nas_rows, 0)

                    # followed_mount honours valid mounted path and rejects bogus values.
                    (state / 'follow-mount').write_text('/home\n')
                    self.assertEqual(disk.followed_mount(sample_m), '/home')
                    (state / 'follow-mount').write_text('/not-mounted\n')
                    self.assertEqual(disk.followed_mount(sample_m), '/')
                    (state / 'follow-mount').write_text('relative/bad\n')
                    self.assertEqual(disk.followed_mount(sample_m), '/')
                finally:
                    db.close()


class GpuFdinfoHogsTests(unittest.TestCase):
    def test_parse_drm_size_and_fdinfo(self):
        self.assertEqual(gpu.parse_drm_size('2048 KiB'), 2048 * 1024)
        self.assertEqual(gpu.parse_drm_size('2 MiB'), 2 * 1024 * 1024)
        self.assertEqual(gpu.parse_drm_size('0'), 0)
        parsed = gpu.parse_fdinfo(
            'pos:\t0\n'
            'drm-driver:\tamdgpu\n'
            'drm-client-id:\t14\n'
            'drm-pdev:\t0000:06:00.0\n'
            'drm-resident-vram:\t128 MiB\n'
            'drm-resident-gtt:\t64 MiB\n'
            'drm-engine-compute:\t500000 ns\n'
        )
        self.assertEqual(parsed['driver'], 'amdgpu')
        self.assertEqual(parsed['pdev'], '0000:06:00.0')
        self.assertEqual(parsed['vram'], 128 * 1024 * 1024)
        self.assertEqual(parsed['gtt'], 64 * 1024 * 1024)
        self.assertEqual(parsed['kind'], 'compute')

    def test_drm_hogs_dedupes_clients_and_skips_suspended_cards(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proc = root / 'proc'
            drm_active = root / 'drm_active'
            drm_asleep = root / 'drm_asleep'
            (drm_active / 'device/power').mkdir(parents=True)
            (drm_active / 'device/power/runtime_status').write_text('active\n')
            (drm_asleep / 'device/power').mkdir(parents=True)
            (drm_asleep / 'device/power/runtime_status').write_text('suspended\n')

            # PID 4242 has two DRM FDs sharing client-id 7 on the active AMD APU,
            # plus one FD on the suspended discrete card (which must be skipped).
            p = proc / '4242'
            (p / 'fd').mkdir(parents=True)
            (p / 'fdinfo').mkdir(parents=True)
            (p / 'comm').write_text('llama-server\n')
            (p / 'cmdline').write_bytes(b'llama-server\x00-m\x00/models/qwen.gguf\x00')
            (p / 'stat').write_text('4242 (llama-server) S ' + ' '.join(['0'] * 18) + ' 987654 0\n')

            os.symlink('/dev/dri/renderD129', p / 'fd/3')
            os.symlink('/dev/dri/card2', p / 'fd/4')
            os.symlink('/dev/dri/renderD128', p / 'fd/5')
            os.symlink('/dev/null', p / 'fd/6')

            apu_fdinfo = (
                'drm-driver:\tamdgpu\n'
                'drm-client-id:\t7\n'
                'drm-pdev:\t0000:06:00.0\n'
                'drm-resident-vram:\t100 MiB\n'
                'drm-resident-gtt:\t300 MiB\n'
                'drm-engine-compute:\t9000 ns\n'
            )
            (p / 'fdinfo/3').write_text(apu_fdinfo)
            (p / 'fdinfo/4').write_text(apu_fdinfo)  # duplicate client-id -> must not double count!
            (p / 'fdinfo/5').write_text(
                'drm-driver:\tamdgpu\n'
                'drm-client-id:\t99\n'
                'drm-pdev:\t0000:01:00.0\n'
                'drm-resident-vram:\t4 GiB\n'
            )

            cards = [
                {'id': 'amd:0', 'vendor': 'amd', 'driver': 'amdgpu', 'pdev': '0000:06:00.0',
                 'drmPath': str(drm_active), 'memUnified': True, 'asleep': False},
                {'id': 'amd:1', 'vendor': 'amd', 'driver': 'amdgpu', 'pdev': '0000:01:00.0',
                 'drmPath': str(drm_asleep), 'memUnified': False, 'asleep': False},
            ]
            rows = gpu.drm_hogs(cards, proc_root=str(proc))
            self.assertEqual(len(rows), 1)
            row = rows[0]
            self.assertEqual(row['pid'], 4242)
            self.assertEqual(row['card'], 'amd:0')
            self.assertEqual(row['name'], 'llama-server  ·  qwen.gguf')
            self.assertEqual(row['memBytes'], 400 * 1024 * 1024)
            self.assertEqual(row['kind'], 'compute')
            self.assertTrue(row['mine'])


class NetPortalUriTests(unittest.TestCase):
    def test_portal_uri_precedence_and_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            low = d / '00-distro.conf'
            high = d / '99-local.conf'
            bad = d / '99-bad.conf'
            low.write_text('[connectivity]\nuri=http://ping.archlinux.org/nm-check.txt\n')
            high.write_text('[main]\ndns=systemd-resolved\n[connectivity]\nuri = https://portal.example.org/check\n')
            bad.write_text('[connectivity]\nuri=javascript:alert(1)\n')

            self.assertEqual(net.portal_uri([low, high]), 'https://portal.example.org/check')
            self.assertEqual(net.portal_uri([low, bad]), 'http://ping.archlinux.org/nm-check.txt')
            self.assertEqual(net.portal_uri([bad]), net.DEFAULT_PORTAL_URI)
            self.assertEqual(net.portal_uri([]), net.DEFAULT_PORTAL_URI)


if __name__ == '__main__':
    unittest.main()
