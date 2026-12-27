"""Regression tests for Pulse collector, installer and model fixes."""
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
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
    def test_route_change_discounts_inflight_reply_and_empty_samples(self):
        old = {'iface': 'eth0', 'gateway': '192.0.2.1'}
        new = dict(old, iface='eth1')
        pings = {name: MagicMock(_obsolete=False) for name in ('gateway', 'internet')}
        samples = {name: [-1, 42] for name in pings}
        with patch.object(net, 'ping_start', side_effect=lambda *args: MagicMock(_obsolete=False)), \
             patch.object(net, 'ping_collect', side_effect=[(False, None), (True, -1), (True, 900), (True, 15)]):
            net.poll_probes(new, old, pings, samples)
            self.assertEqual(samples, {'gateway': [], 'internet': []})
            net.poll_probes(new, new, pings, samples)
            self.assertEqual(samples, {'gateway': [], 'internet': [15]})
        self.assertIsNone(net.summarize([])['loss'])
        self.assertEqual(net.summarize([None, 5, -1])['loss'], 50)

    def test_handoff_preserves_measured_bytes_and_coverage(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(net, 'STATE', Path(tmp)):
            db = net.db_open()
            try:
                interval = net.TrafficInterval()
                for ts, name, rate, dt in [(36000, 'a', 0, 0), (36002, 'a', 100, 2),
                                           (36006, 'a', 40, 4), (36008, 'b', 90, 2), (36010, '', 0, 2)]:
                    interval.add(db, {'ts': ts, 'iface': {'name': name}, 'rates': {'tx': rate, 'rx': 0},
                                      'ping': {'internet': rate}, 'wifi': {}}, dt)
                interval.flush(db)
                for seconds in (3600, 86400, 0):
                    summary = net.usage(db, seconds, 36011)
                    self.assertEqual(summary['recorded'], 8)
                    self.assertEqual(summary['ifaces'], [['a', 0, 360], ['b', 0, 180]])
            finally:
                db.close()

    def test_retry_replaces_hourly_bytes_without_flattening_peaks(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(net, 'STATE', Path(tmp)):
            db = net.db_open()
            try:
                for ts, value in ((36015, 5), (36015, 10), (36030, 90)):
                    net.record(db, ts, 0, value, value, None, 'eth0', 15)
                result = net.history(db, 86400, now=36045)
                self.assertEqual(result['points'][0][3], 50)
                self.assertEqual((result['peakTx'], result['peakLatency']), (90, 90))
                self.assertEqual(result['totalTx'], 1500)
                self.assertEqual(net.usage(db, 86400, 36045)['totalTx'], 1500)
            finally:
                db.close()

    def test_peak_disk_write_is_not_a_bucket_average(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(disk, 'STATE', Path(tmp)):
            db = disk.db_open()
            try:
                for ts, value in ((36015, 10), (36030, 90)):
                    db.execute('INSERT INTO samples VALUES (?,?,?,?,?,?,?,?)', (ts, 0, 0, value, 0, 0, 0, 'test'))
                result = disk.history(db, 86400, now=36045)
                self.assertEqual(result['points'][0][3], 50)
                self.assertEqual(result['peakWrite'], 90)
            finally:
                db.close()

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


@unittest.skipUnless(shutil.which('bun') or shutil.which('node'), 'JS runtime required for model tests')
class PanelModelTests(unittest.TestCase):
    def run_js(self, assertions):
        prelude = r"""
            const assert = require('node:assert/strict')
            const fs = require('node:fs')
            // Evaluate the panel's pure QML libraries with explicit imports.
            function load(file, exports, imports = {}) {
                const source = fs.readFileSync(file, 'utf8').replace(/^\.(pragma|import).*$/gm, '')
                return Function(...Object.keys(imports), source + '\nreturn {' + exports + '}')(...Object.values(imports))
            }
            const Panel = load('Model.js', 'nextAutoKey,pageIndex,barReadout')
            const C = load('sections/Constraints.js',
                'staleSample,leading,median,filteredPing,cpu,ram,disk,net,gpu,lastHourMover')
            const CPU = load('sections/CpuModel.js', 'readout,clamp')
            const RAM = load('sections/RamModel.js', 'readout')
            const Disk = load('sections/DiskModel.js', 'readout')
            const GPU = load('sections/GpuModel.js', 'readout', {Shared: CPU})
            const Net = load('sections/NetModel.js', 'readout,health,healthLabel', {Constraints: C})
        """
        subprocess.run([shutil.which('bun') or shutil.which('node'), '-e', prelude + assertions],
                       cwd=ROOT, check=True, timeout=15)

    def test_compact_bar_preserves_units_alerts_and_full_captions(self):
        self.run_js("""
            const disk = {prefix:'disk', sectionTitle:'Disk', headline:'395.2 GiB', tag:'FREE'}
            const show = (d, auto=true, clear=true) => Panel.barReadout(d, auto, clear, 'LOW SPACE')
            assert.deepEqual(show(disk), {value:'395.2', caption:'GiB OK', full:'ALL CLEAR'})
            assert.equal(show(disk, true, false).caption, 'GiB LOW')
            assert.equal(show(disk, true, false).full, 'DISK · LOW SPACE')
            assert.equal(show(disk, false).caption, 'GiB FREE')
            assert.equal(show(disk, false).full, 'DISK · FREE')
            assert.equal(show({...disk, headline:'—', stale:true}, false).caption, 'OFFLINE')
            assert.equal(show({...disk, headline:'39.9%'}, false).caption, 'FREE')
            assert.equal(show(null).full, 'WAITING FOR TELEMETRY')
            const net = {prefix:'net', sectionTitle:'Network', headline:'2.5 Gbit/s', mode:1, tag:'LINK SPEED'}
            assert.equal(show(net).caption, 'Gbit/s OK')
            assert.equal(show(net, false).caption, 'Gbit/s LINK')
            assert.equal(show(net, false).full, 'NETWORK · LINK SPEED')
            assert.equal(show({...net, mode:3}).value, net.headline)
            assert.equal(show({...net, mode:4, tag:'AVAILABLE'}, false).caption, 'AVAILABLE')
            assert.equal(show({...net, headline:'↓ 1.2M', mode:0}).value, '↓ 1.2M')
            assert.equal(show({...net, headline:'-55 dBm'}).value, '-55')
            assert.equal(show({...disk, headline:'24.1%'}).value, '24.1%')
        """)

    def test_cpu_throttling_fits_under_the_percentage(self):
        self.run_js("""
            const cpu = {prefix:'cpu', sectionTitle:'CPU', headline:'3.9%', tag:'BUSY'}
            const alert = d => Panel.barReadout(d, true, false, 'THROTTLING')
            assert.deepEqual(alert(cpu), {value:'3.9%', caption:'LIMIT', full:'CPU · THROTTLING'})
            assert.equal(alert({...cpu, headline:'4.53 GHz'}).caption, 'GHz LIMIT')
            assert.equal(alert({...cpu, stale:true}).full, 'CPU · OFFLINE')
            assert.equal(Panel.barReadout(cpu, false, false, 'THROTTLING').caption, 'BUSY')
        """)

    def test_alert_changes_and_muting_override_margin(self):
        self.run_js("""
            const current = {prefix:'cpu', concern:0.6, topConstraint:{band:'noticeable'}}
            const other = {prefix:'ram', concern:0.61, topConstraint:{band:'noticeable'}}
            const pick = muted => Panel.nextAutoKey(current, other, muted, 0.08)
            assert.equal(pick(false), 'cpu')
            assert.equal(pick(true), 'ram')
            other.concern = 0.62
            other.topConstraint.band = 'tight'
            assert.equal(pick(false), 'ram')
            assert.equal(Panel.pageIndex([{key:'cpu'}], 'invalid'), -1)
            assert.equal(C.staleSample(100,110,15), false)
            for (const ts of [undefined,NaN,0,80,130]) assert.equal(C.staleSample(ts,110,15), true)
            for (const rows of [C.cpu(null,true), C.ram(null,true), C.disk(null,'/',null,null,true),
                                C.net(null,true), C.gpu(null,true)]) assert.equal(C.leading(rows).severity, 1)
        """)

    def test_live_rank_and_non_numeric_readouts(self):
        self.run_js("""
            const cpu = {ts:1,warm:true,profile:'power-saver',busyPct:10,throttle:{perMinute:1}}
            assert.equal(C.leading(C.cpu(cpu,false)).key, 'load')
            assert.equal(C.leading(C.ram({ts:1,total:10,availablePct:30,zram:{physical:9}},false)).key,'headroom')
            const drive = {mount:'/',freePct:0,responsive:false}
            const disk = {ts:1,warm:true,filesystems:[drive]}
            assert.ok(!C.disk(disk,'/',drive,null,false).some(row => row.key === 'space'))
            const gpu = {ts:1,warm:true,present:true,throttleActive:['swPowerCap'],throttleRate:{power:60}}
            assert.equal(C.leading(C.gpu(gpu,false)).label, 'Power cap')
            assert.equal(C.leading(C.gpu(gpu,false)).value, '60 s/min')
            assert.equal(C.leading(C.gpu({ts:1,present:false},false)).severity, 0)
            assert.equal(CPU.readout(cpu,0), '10.0%')
            assert.equal(CPU.readout(cpu,1), '—')
            assert.equal(RAM.readout({total:10,availablePct:null},0), '—')
            assert.equal(Disk.readout(disk,0,'/'), '—')
            assert.equal(GPU.readout({warm:true,present:false,busyPct:0},0), '—')
            assert.equal(C.lastHourMover([{prefix:'cpu',histories:{}}]), 'Waiting for history.')
        """)

    def test_filtered_probes_and_real_loss_agree_across_views(self):
        self.run_js("""
            assert.equal(C.median([null,-1,1,3],0), 2)
            const n = {ts:1,warm:true,online:true,connectivity:'full',
                       ping:{loss:100,internet:-1,gateway:2},tcpRates:{OutSegs:40,RetransSegs:0}}
            assert.equal(C.filteredPing(n), true)
            assert.equal(Net.health(n),100)
            assert.equal(Net.healthLabel(n),'ICMP PROBE FILTERED')
            assert.ok(C.net(n,false).find(row=>row.key==='loss').informational)
            n.tcpRates.RetransSegs=5
            assert.equal(C.filteredPing(n), false)
            assert.equal(C.leading(C.net(n,false)).key, 'loss')
            assert.ok(Net.health(n)<20)
            assert.equal(Net.healthLabel(n),'INTERNET NOT ANSWERING')
        """)


class InstallerTests(unittest.TestCase):
    def test_retire_superseded_ignores_missing_shell(self):
        with patch('subprocess.run', side_effect=FileNotFoundError('no omarchy-shell')):
            installer.retire_superseded()

    def test_update_layout_on_empty_shell_json(self):
        out = json.loads(installer.update_layout(b'{}').decode('utf-8'))
        self.assertEqual(out['bar']['layout']['right'], [{'id': installer.PLUGIN_ID}])

    def test_normalizes_string_and_merges_settings_once_in_first_position(self):
        widget = installer.PLUGIN_ID
        layout = {'left': ['time', widget, 'battery'], 'center': [{'id': widget, 'barSource': 'cpu'}],
                  'right': [{'id': widget, 'cpu.displayMode': 2, 'barSource': 'gpu'}]}
        payload = json.dumps({'bar': {'layout': layout}}).encode()
        updated = installer.update_layout(payload)
        self.assertEqual(installer.update_layout(updated), updated)
        result = json.loads(updated)['bar']['layout']
        self.assertEqual(result['left'], ['time', {'id': widget, 'barSource': 'cpu', 'cpu.displayMode': 2}, 'battery'])
        self.assertEqual((result['center'], result['right']), ([], []))

    def test_failed_restart_restores_plugin_checkout_units_and_fresh_install(self):
        def systemctl(command, **kwargs):
            if command[2:] == ['restart', installer.UNITS[1]] and 'capture_output' not in kwargs:
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 1 if command[2].startswith('is-') else 0)

        for upgrade in (True, False):
            with self.subTest(upgrade=upgrade), tempfile.TemporaryDirectory() as tmp, \
                    patch.object(Path, 'home', return_value=Path(tmp)), patch('builtins.print'), \
                    patch('subprocess.run', side_effect=systemctl):
                parent = Path(tmp) / '.config/omarchy/plugins'
                plugin = parent / installer.PLUGIN_ID
                units = Path(tmp) / '.config/systemd/user'
                if upgrade:
                    (plugin / '.git').mkdir(parents=True)
                    (plugin / '.git/HEAD').write_text('existing')
                    (plugin / 'Panel.qml').write_text('original')
                    units.mkdir(parents=True)
                    (units / installer.UNITS[0]).write_text('old unit')
                with self.assertRaises(subprocess.CalledProcessError):
                    installer.main()
                self.assertEqual(plugin.exists(), upgrade)
                self.assertEqual(len(list(units.glob('*.service'))), int(upgrade))
                if upgrade:
                    self.assertEqual((plugin / '.git/HEAD').read_text(), 'existing')
                    self.assertEqual((plugin / 'Panel.qml').read_text(), 'original')
                    self.assertEqual((units / installer.UNITS[0]).read_text(), 'old unit')

    def test_partial_adoption_keeps_unpublished_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(Path, 'home', return_value=Path(tmp)), \
                patch('subprocess.run'), patch('builtins.print'):
            dest = Path(tmp) / '.config/omarchy/plugins' / installer.PLUGIN_ID
            dest.mkdir(parents=True)
            (dest / 'notes').write_text('keep me')
            (dest / 'tools').mkdir()
            rename = Path.rename

            def fail_move(path, target):
                if path.name == 'tools':
                    raise PermissionError('unmovable tools')
                return rename(path, target)

            with patch.object(Path, 'rename', fail_move), self.assertRaises(PermissionError):
                installer.main()
            self.assertEqual((dest / 'notes').read_text(), 'keep me')
            self.assertTrue((dest / 'tools').is_dir())
            self.assertFalse((dest / 'Panel.qml').exists())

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
