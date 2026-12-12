"""Regression tests for Pulse v1.4.0 collector, installer and model fixes."""
import importlib.util
import io
import json
import os
from pathlib import Path
import struct
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch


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


disk = load_module('disk_pulse_test', ROOT / 'collectors' / 'disk_pulse.py')
net = load_module('net_pulse_test', ROOT / 'collectors' / 'net_pulse.py')
ram = load_module('ram_pulse_test', ROOT / 'collectors' / 'ram_pulse.py')
gpu = load_module('gpu_pulse_v140_test', ROOT / 'collectors' / 'gpu_pulse.py', patch_nvml=True)
installer = load_module('install_test', ROOT / 'install.py')


class DiskRemoteProbeCacheTests(unittest.TestCase):
    def test_good_remote_mount_is_reused_within_poll_interval(self):
        probe = disk.RemoteProbe()
        calls = []

        def fake_statvfs(path):
            calls.append(path)
            return MagicMock(f_frsize=4096, f_blocks=1000, f_bavail=500, f_bfree=500)

        with patch('os.statvfs', side_effect=fake_statvfs):
            probe.start('/mnt/nas', max_age=30.0)
            probe.wait(['/mnt/nas'], deadline=2.0)
            first_val, first_ok = probe.read('/mnt/nas')
            self.assertTrue(first_ok)
            self.assertEqual(first_val[0], 4096 * 1000)

            # Second tick within 30 s must reuse the cached reading without another statvfs.
            probe.start('/mnt/nas', max_age=30.0)
            probe.wait(['/mnt/nas'], deadline=2.0)
            second_val, second_ok = probe.read('/mnt/nas')
            self.assertTrue(second_ok)
            self.assertEqual(second_val, first_val)
            self.assertEqual(len(calls), 1)

            # An expired cache (max_age=0) triggers a fresh probe.
            probe.start('/mnt/nas', max_age=0)
            probe.wait(['/mnt/nas'], deadline=2.0)
            self.assertEqual(len(calls), 2)


class NetCollectorTests(unittest.TestCase):
    def test_talkers_want_processes_gating(self):
        with tempfile.TemporaryDirectory() as tmp:
            marker = Path(tmp) / 'want-processes'
            with patch.object(net, 'WANT_PROCESSES', marker):
                self.assertFalse(net.processes_wanted())
                marker.write_text('1')
                self.assertTrue(net.processes_wanted())
                stale = time.time() - net.WANT_TTL - 10
                os.utime(marker, (stale, stale))
                self.assertFalse(net.processes_wanted())

    def test_ping_collect_closes_stdout_and_parses_rtt(self):
        proc = MagicMock()
        proc.poll.return_value = 0
        proc.returncode = 0
        stream = io.StringIO('64 bytes from 1.1.1.1: icmp_seq=1 ttl=57 time=12.4 ms\n')
        proc.stdout = stream
        done, rtt = net.ping_collect(proc)
        self.assertTrue(done)
        self.assertAlmostEqual(rtt, 12.4)
        self.assertTrue(stream.closed)

    def test_ping_collect_kills_hung_ping(self):
        proc = MagicMock()
        proc.poll.return_value = None
        proc._started = time.monotonic() - 10.0
        stream = io.StringIO('')
        proc.stdout = stream
        done, rtt = net.ping_collect(proc)
        self.assertTrue(done)
        self.assertEqual(rtt, -1)
        proc.kill.assert_called_once()
        self.assertTrue(stream.closed)

    def test_ping_target_handles_ipv6_link_local_zones_and_rejects_bad_input(self):
        self.assertEqual(net.ping_target('1.1.1.1'), '1.1.1.1')
        self.assertEqual(net.ping_target('2606:4700:4700::1111'), '2606:4700:4700::1111')
        self.assertEqual(net.ping_target('fe80::1', 'wlan0'), 'fe80::1%wlan0')
        self.assertEqual(net.ping_target('fe80::1%eth0', 'wlan0'), 'fe80::1%eth0')
        self.assertEqual(net.ping_target('fe80::1%wlan0;id'), '')
        self.assertEqual(net.ping_target('-f'), '')


class RamSwapHistoryTests(unittest.TestCase):
    def test_disk_swap_pct_excludes_zram(self):
        # zram-only host reports 0% disk swap even when zram is half full.
        zram_only = {
            'swapTotal': 8 * 1024**3,
            'swapUsed': 4 * 1024**3,
            'swaps': [{'name': '/dev/zram0', 'total': 8 * 1024**3, 'used': 4 * 1024**3}],
        }
        self.assertEqual(ram.disk_swap_pct(zram_only), 0.0)

        # Mixed host reports only the disk swapfile share.
        mixed = {
            'swapTotal': 48 * 1024**3,
            'swapUsed': 10 * 1024**3,
            'swaps': [
                {'name': '/dev/zram0', 'total': 16 * 1024**3, 'used': 6 * 1024**3},
                {'name': '/swap/swapfile', 'total': 32 * 1024**3, 'used': 4 * 1024**3},
            ],
        }
        self.assertAlmostEqual(ram.disk_swap_pct(mixed), 12.5)

        # Legacy snapshot without swaps list falls back cleanly.
        legacy = {'swapTotal': 1000, 'swapUsed': 250}
        self.assertAlmostEqual(ram.disk_swap_pct(legacy), 25.0)


class GpuMetadataTests(unittest.TestCase):
    def test_sysfs_driver_requires_symlink(self):
        with tempfile.TemporaryDirectory() as tmp:
            dev = Path(tmp) / 'device'
            dev.mkdir()
            self.assertEqual(gpu.sysfs_driver(str(dev)), '')
            target = Path(tmp) / 'amdgpu'
            target.mkdir()
            os.symlink(target, dev / 'driver')
            self.assertEqual(gpu.sysfs_driver(str(dev)), 'amdgpu')

    def test_amd_apu_is_not_marked_discrete(self):
        with tempfile.TemporaryDirectory() as tmp:
            card = Path(tmp) / 'card1'
            dev = card / 'device'
            dev.mkdir(parents=True)
            for k, v in (('mem_info_vram_total', 512 * 1024**2),
                         ('mem_info_vram_used', 256 * 1024**2),
                         ('mem_info_gtt_total', 7 * 1024**3),
                         ('mem_info_gtt_used', 1 * 1024**3),
                         ('gpu_busy_percent', 12)):
                (dev / k).write_text(str(v) + '\n')
            (dev / 'gpu_metrics').write_bytes(struct.pack('<HBB', 264, 2, 1) + bytes(16))
            with patch.object(gpu, 'AMD', [str(card)]), \
                 patch.object(gpu, 'INTEL', []), \
                 patch.object(gpu, 'nvidia_cards', return_value=[]):
                cards, _ = gpu.sample_cards(None)
                self.assertEqual(len(cards), 1)
                self.assertTrue(cards[0]['memUnified'])
                self.assertFalse(cards[0]['discrete'])


class InstallerTests(unittest.TestCase):
    def test_retire_superseded_ignores_missing_shell(self):
        with patch('subprocess.run', side_effect=FileNotFoundError('no omarchy-shell')):
            installer.retire_superseded()

    def test_update_layout_on_empty_shell_json(self):
        out = json.loads(installer.update_layout(b'{}').decode('utf-8'))
        self.assertEqual(out['bar']['layout']['right'], [{'id': installer.PLUGIN_ID}])

    def test_manifest_version_matches_release(self):
        manifest = json.loads((ROOT / 'manifest.json').read_text())
        changelog = (ROOT / 'CHANGELOG.md').read_text()
        self.assertIn(f"## {manifest['version']} - ", changelog)

    def test_qml_url_decoding_and_xdg_state_hygiene(self):
        qml_files = [ROOT / 'Panel.qml'] + sorted((ROOT / 'sections').glob('*.qml'))
        for path in qml_files:
            text = path.read_text()
            for lineno, line in enumerate(text.splitlines(), 1):
                if 'Qt.resolvedUrl(' in line and "replace(/^file:\\/\\//" in line:
                    self.assertIn('decodeURIComponent(', line, f'{path.name}:{lineno} missing decodeURIComponent')
                if "Quickshell.env('XDG_STATE_HOME')" in line:
                    self.assertIn('stateDir(', line, f'{path.name}:{lineno} bypasses stateDir()')
                if 'root.points[root.hoverIndex]' in line:
                    self.fail(f'{path.name}:{lineno} uses unguarded root.points[root.hoverIndex]')


if __name__ == '__main__':
    unittest.main()
