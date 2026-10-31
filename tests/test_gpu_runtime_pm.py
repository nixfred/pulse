"""Issue #11: the GPU collector must not keep a hybrid laptop's dGPU awake.

Everything here runs on a fake sysfs tree and a fake NVML. No test opens the
real NVML or touches a real card: the module is imported with `ctypes.CDLL`
patched out, so its import-time hardware scan finds no driver.
"""
import importlib.util
import os
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import MagicMock, patch


SOURCE = Path(__file__).resolve().parents[1] / 'collectors' / 'gpu_pulse.py'
spec = importlib.util.spec_from_file_location('gpu_pulse', SOURCE)
gpu = importlib.util.module_from_spec(spec)
with patch('ctypes.CDLL', side_effect=OSError('no NVML in tests')):
    spec.loader.exec_module(gpu)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text + '\n')


class FakePci(object):
    """A /sys/bus/pci/devices tree."""

    def __init__(self, root):
        self.root = Path(root)
        self.drivers = self.root.parent / 'drivers'

    def add(self, addr, vendor='0x10de', klass='0x030000', driver='nvidia',
            control='auto', status='active', delay=None):
        dev = self.root / addr
        write(dev / 'vendor', vendor)
        write(dev / 'class', klass)
        write(dev / 'power/control', control)
        write(dev / 'power/runtime_status', status)
        if delay is not None:
            write(dev / 'power/autosuspend_delay_ms', str(delay))
        if driver and not (dev / 'driver').is_symlink():
            target = self.drivers / driver
            target.mkdir(parents=True, exist_ok=True)
            os.symlink(target, dev / 'driver')
        return dev

    def status(self, addr, value):
        write(self.root / addr / 'power/runtime_status', value)


class PowerStateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        (Path(self.tmp.name) / 'devices').mkdir()
        self.pci = FakePci(Path(self.tmp.name) / 'devices')
        patcher = patch.object(gpu, 'PCI_ROOT', str(self.pci.root))
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_no_nvidia_card_is_unmanaged(self):
        self.pci.add('0000:00:02.0', vendor='0x8086')
        self.assertEqual(gpu.power_state()['mode'], 'unmanaged')

    def test_suspended_card_is_asleep(self):
        self.pci.add('0000:01:00.0', status='suspended')
        self.assertEqual(gpu.power_state()['mode'], 'asleep')

    def test_suspending_counts_as_asleep(self):
        self.pci.add('0000:01:00.0', status='suspending')
        self.assertEqual(gpu.power_state()['mode'], 'asleep')

    def test_active_and_resuming_are_awake(self):
        for status in ('active', 'resuming', ''):
            with self.subTest(status=status):
                self.pci.add('0000:01:00.0', status=status)
                self.assertEqual(gpu.power_state()['mode'], 'awake')

    def test_runtime_pm_off_is_unmanaged_even_when_status_says_suspended(self):
        # A desktop card: control=on. Whatever the status file says, keep the
        # old always-on behaviour.
        self.pci.add('0000:01:00.0', control='on', status='suspended')
        self.assertEqual(gpu.power_state()['mode'], 'unmanaged')

    def test_audio_function_is_ignored(self):
        # The HDMI-audio function suspends on its own while the GPU is active.
        self.pci.add('0000:01:00.0', status='active')
        self.pci.add('0000:01:00.1', klass='0x040300', status='suspended')
        state = gpu.power_state()
        self.assertEqual(state['mode'], 'awake')
        self.assertEqual(state['count'], 1)

    def test_audio_function_alone_does_not_make_the_card_asleep(self):
        self.pci.add('0000:01:00.0', status='active')
        self.pci.add('0000:01:00.1', klass='0x040300', status='suspended')
        self.assertNotEqual(gpu.power_state()['mode'], 'asleep')

    def test_card_bound_to_vfio_or_nouveau_is_not_ours(self):
        for driver in ('vfio-pci', 'nouveau', None):
            with self.subTest(driver=driver):
                self.pci.add('0000:01:00.0', driver=driver, status='suspended')
                # add() cannot replace an existing symlink, so start clean.
                self.assertEqual(gpu.power_state()['mode'], 'unmanaged')
                shutil.rmtree(self.pci.root / '0000:01:00.0')

    def test_any_unmanaged_card_makes_the_set_unmanaged(self):
        self.pci.add('0000:01:00.0', status='suspended')
        self.pci.add('0000:02:00.0', control='on', status='active')
        self.assertEqual(gpu.power_state()['mode'], 'unmanaged')

    def test_one_card_awake_means_awake(self):
        self.pci.add('0000:01:00.0', status='suspended')
        self.pci.add('0000:02:00.0', status='active')
        self.assertEqual(gpu.power_state()['mode'], 'awake')

    def test_autosuspend_delay_is_read_when_the_driver_offers_it(self):
        self.pci.add('0000:01:00.0', status='active', delay=15000)
        self.assertEqual(gpu.power_state()['delayS'], 15.0)

    def test_unreadable_or_zero_delay_reads_as_none(self):
        self.pci.add('0000:01:00.0', status='active', delay=0)
        self.assertIsNone(gpu.power_state()['delayS'])


class DozeTests(unittest.TestCase):
    def test_idle_for_twelve_seconds_releases_the_card(self):
        doze = gpu.Doze()
        self.assertFalse(doze.observe(True, 100.0))
        self.assertFalse(doze.observe(True, 106.0))
        self.assertFalse(doze.observe(True, 111.9))
        self.assertTrue(doze.observe(True, 112.0))
        self.assertEqual(doze.phase, 'waiting')

    def test_any_busy_sample_restarts_the_idle_clock(self):
        doze = gpu.Doze()
        doze.observe(True, 100.0)
        doze.observe(False, 109.0)
        self.assertFalse(doze.observe(True, 112.0))
        self.assertFalse(doze.observe(True, 123.0))
        self.assertTrue(doze.observe(True, 124.0))

    def test_waits_for_the_card_to_suspend_then_gives_up(self):
        doze = gpu.Doze()
        doze.observe(True, 0.0)
        self.assertTrue(doze.observe(True, 12.0))
        self.assertEqual(doze.awake(15.0, None), 'wait')
        self.assertEqual(doze.awake(41.9, None), 'wait')
        # Still awake at 30 s: something else holds it. Poll again.
        self.assertEqual(doze.awake(42.0, None), 'sample')
        self.assertEqual(doze.phase, 'live')

    def test_gives_up_later_when_the_driver_reports_a_long_autosuspend_delay(self):
        doze = gpu.Doze()
        doze.observe(True, 0.0)
        doze.observe(True, 12.0)
        self.assertEqual(doze.awake(12.0 + 59.0, 20.0), 'wait')
        self.assertEqual(doze.awake(12.0 + 60.0, 20.0), 'sample')

    def test_backs_off_longer_after_each_failed_wait(self):
        doze = gpu.Doze()
        now = 0.0
        quiet = []
        for _ in range(6):
            doze.observe(True, now)
            now = max(now + 12.0, doze.quiet_until)
            while not doze.observe(True, now):
                now += 3.0
            now += 31.0
            self.assertEqual(doze.awake(now, None), 'sample')
            quiet.append(doze.quiet_until - now)
        self.assertEqual(quiet, [300.0, 600.0, 1200.0, 2400.0, 3600.0, 3600.0])

    def test_no_release_during_the_quiet_period(self):
        doze = gpu.Doze()
        doze.observe(True, 0.0)
        doze.observe(True, 12.0)
        doze.awake(50.0, None)
        self.assertFalse(doze.observe(True, 100.0))
        self.assertFalse(doze.observe(True, 340.0))
        self.assertTrue(doze.observe(True, 351.0))

    def test_sleeping_resets_the_backoff(self):
        doze = gpu.Doze()
        doze.observe(True, 0.0)
        doze.observe(True, 12.0)
        doze.awake(50.0, None)
        self.assertEqual(doze.holdoff, 600.0)
        doze.asleep()
        self.assertEqual(doze.holdoff, 300.0)
        self.assertEqual(doze.quiet_until, 0.0)

    def test_waking_from_sleep_samples_at_once_and_does_not_doze_straight_back(self):
        doze = gpu.Doze()
        doze.asleep()
        self.assertEqual(doze.awake(500.0, None), 'sample')
        self.assertEqual(doze.phase, 'live')
        self.assertFalse(doze.observe(True, 500.0))
        self.assertFalse(doze.observe(True, 505.0))

    def test_unmanaged_cancels_a_wait(self):
        doze = gpu.Doze()
        doze.observe(True, 0.0)
        doze.observe(True, 12.0)
        doze.unmanaged()
        self.assertEqual(doze.phase, 'live')


class FakeNvml(object):
    """Counts how often the collector talks to NVML."""

    def __init__(self, busy=0, procs=()):
        self.handles = ['h0']
        self.busy = busy
        self.procs = list(procs)
        self.sampled = 0
        self.stopped = 0
        self.reason = ''

    def start(self):
        return True

    def stop(self):
        self.stopped += 1

    def driver(self):
        return '999.99'

    def sample(self, handle):
        self.sampled += 1
        return {'vendor': 'nvidia', 'name': 'Test GPU', 'busyPct': self.busy,
                'memTotal': 8 << 30, 'memUsed': 1 << 20, 'memUsedPct': 0.0,
                'throttleReasons': [], 'throttleActive': [], 'violations': {}}

    def processes(self, handle):
        return list(self.procs)


class CollectorBehaviourTests(unittest.TestCase):
    """The collector as a whole, against a fake card whose sleep we control."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        (Path(self.tmp.name) / 'devices').mkdir()
        self.pci = FakePci(Path(self.tmp.name) / 'devices')
        self.pci.add('0000:01:00.0', status='active')
        self.pci.add('0000:01:00.1', klass='0x040300', status='suspended')
        self.nvml = FakeNvml()
        saved = (gpu.NVML, gpu.NVML_READY, gpu.NVML_PAUSED, gpu.DOZE, gpu.LAST_DRIVER)
        self.addCleanup(lambda: [setattr(gpu, n, v) for n, v in zip(
            ('NVML', 'NVML_READY', 'NVML_PAUSED', 'DOZE', 'LAST_DRIVER'), saved)])
        gpu.DOZE = gpu.Doze()
        gpu.NVML = self.nvml
        gpu.NVML_READY = True
        gpu.NVML_PAUSED = False
        for patcher in (patch.object(gpu, 'PCI_ROOT', str(self.pci.root)),
                        patch.object(gpu, 'Nvml', lambda: self.nvml)):
            patcher.start()
            self.addCleanup(patcher.stop)

    def tick(self, now, previous=None):
        return gpu.nvidia_cards(previous, now)

    def test_a_suspended_card_is_never_asked_anything(self):
        self.pci.status('0000:01:00.0', 'suspended')
        cards = self.tick(0.0)
        self.assertEqual(self.nvml.sampled, 0)
        self.assertEqual(self.nvml.stopped, 1)           # NVML closed, fds released
        self.assertFalse(gpu.NVML_READY)
        self.assertTrue(cards[0]['asleep'])
        self.assertEqual(cards[0]['busyPct'], 0.0)
        self.assertIsNone(cards[0]['powerW'])            # unknown, not 0 W
        self.assertIsNone(cards[0]['tempC'])

    def test_asleep_card_keeps_the_name_it_had_when_awake(self):
        prior = {'cards': [{'vendor': 'nvidia', 'name': 'RTX Test', 'memTotal': 123}]}
        self.pci.status('0000:01:00.0', 'suspended')
        card = self.tick(0.0, prior)[0]
        self.assertEqual(card['name'], 'RTX Test')
        self.assertEqual(card['memTotal'], 123)

    def test_nothing_reopens_nvml_while_the_card_sleeps(self):
        self.pci.status('0000:01:00.0', 'suspended')
        for second in range(0, 60, 3):
            self.tick(float(second))
        self.assertEqual(self.nvml.sampled, 0)
        self.assertFalse(gpu.NVML_READY)

    def test_card_that_wakes_is_sampled_again(self):
        self.pci.status('0000:01:00.0', 'suspended')
        self.tick(0.0)
        self.pci.status('0000:01:00.0', 'active')
        cards = self.tick(3.0)
        self.assertEqual(self.nvml.sampled, 1)
        self.assertTrue(gpu.NVML_READY)
        self.assertFalse(cards[0].get('asleep'))

    def test_busy_card_is_sampled_every_tick_and_never_released(self):
        self.nvml.busy = 70
        for second in range(0, 120, 3):
            self.tick(float(second))
        self.assertEqual(self.nvml.sampled, 40)
        self.assertTrue(gpu.NVML_READY)

    def test_idle_card_with_a_process_on_it_is_not_released(self):
        # Ollama with a model loaded: 0% busy, but it holds the card.
        self.nvml.procs = [{'pid': 1}]
        for second in range(0, 120, 3):
            self.tick(float(second))
        self.assertTrue(gpu.NVML_READY)
        self.assertEqual(self.nvml.sampled, 40)

    def test_idle_card_is_released_after_twelve_quiet_seconds(self):
        previous = None
        for second in (0.0, 3.0, 6.0, 9.0):
            previous = {'cards': self.tick(second, previous)}
            self.assertTrue(gpu.NVML_READY)
        previous = {'cards': self.tick(12.0, previous)}
        self.assertFalse(gpu.NVML_READY)                  # NVML closed after that sample
        self.assertEqual(self.nvml.sampled, 5)
        # While it settles, no questions, and the old numbers are marked.
        for second in (15.0, 18.0, 30.0, 41.0):
            cards = self.tick(second, previous)
            previous = {'cards': cards}
            self.assertTrue(cards[0]['dozing'])
        self.assertEqual(self.nvml.sampled, 5)
        # Then it suspends: still no questions, and now it is reported asleep.
        self.pci.status('0000:01:00.0', 'suspended')
        cards = self.tick(44.0, previous)
        self.assertTrue(cards[0]['asleep'])
        self.assertEqual(self.nvml.sampled, 5)

    def test_released_card_that_never_suspends_goes_back_to_sampling(self):
        previous = None
        for second in (0.0, 3.0, 6.0, 9.0, 12.0):
            previous = {'cards': self.tick(second, previous)}
        self.assertFalse(gpu.NVML_READY)
        cards = self.tick(43.0, previous)                 # past the 30 s settle
        self.assertTrue(gpu.NVML_READY)
        self.assertEqual(self.nvml.sampled, 6)
        self.assertFalse(cards[0].get('dozing'))
        # And it does not try to let go again for the quiet period.
        for second in (46.0, 49.0, 52.0, 70.0, 200.0):
            self.tick(second, {'cards': cards})
            self.assertTrue(gpu.NVML_READY)

    def test_runtime_pm_off_behaves_exactly_as_before(self):
        write(self.pci.root / '0000:01:00.0/power/control', 'on')
        for second in range(0, 300, 3):
            self.tick(float(second))
        self.assertTrue(gpu.NVML_READY)
        self.assertEqual(self.nvml.sampled, 100)
        self.assertEqual(self.nvml.stopped, 0)

    def test_no_pci_nvidia_function_behaves_exactly_as_before(self):
        # Containers, Jetson-class SoCs and odd sysfs layouts: keep polling.
        shutil.rmtree(self.pci.root / '0000:01:00.0')
        for second in range(0, 120, 3):
            self.tick(float(second))
        self.assertTrue(gpu.NVML_READY)
        self.assertEqual(self.nvml.sampled, 40)

    def test_snapshot_fields_report_asleep_and_cache_the_driver(self):
        self.tick(0.0)                                    # awake: remembers the driver
        self.pci.status('0000:01:00.0', 'suspended')
        with patch.object(gpu, 'intel_cards', return_value=[]), patch.object(gpu, 'AMD', []), \
                patch.object(gpu, 'INTEL', []):
            m = gpu.metrics({'cards': [{'vendor': 'nvidia', 'name': 'Test GPU'}]})
        self.assertTrue(m['asleep'])
        self.assertFalse(m['dozing'])
        self.assertTrue(m['present'])
        self.assertEqual(m['name'], 'Test GPU')
        self.assertEqual(m['driver'], '999.99')
        self.assertEqual(m['busyPct'], 0.0)
        self.assertIsNone(m['powerW'])


if __name__ == '__main__':
    unittest.main()
