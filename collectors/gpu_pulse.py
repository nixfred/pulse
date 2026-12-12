#!/usr/bin/env python3
"""GPU Pulse: unprivileged telemetry, persistent history, focus-only navigation.

Three vendors, one shape:

  NVIDIA  `libnvidia-ml.so.1` through ctypes. A full sample measures 0.017 ms
          against 46-52 ms to fork `nvidia-smi`, so this daemon reads the same
          numbers `nvidia-smi` prints for roughly 1/2800th of the cost. That
          matters here: this plugin already had to be taught not to spend a
          slice of a core on readings nobody asked for, and a fork every three
          seconds would have put it straight back.
  Intel   i915/xe sysfs. `rc6_residency_ms` counts deep-idle time, so busy is
          what is left of the wall clock. Cross-checked on this machine against
          the per-client `drm-engine-render` deltas in fdinfo: 90% rc6-busy
          against 71% engine-busy, which is the gap you expect (a gt can be
          awake with nothing submitted).
  AMD     amdgpu's documented sysfs ABI, verified on vic's integrated Radeon
          (busy, VRAM, temperature and power all read correctly there).

Every field degrades on its own. This laptop's NVML refuses fan speed and the
temperature threshold, so they come back as null and the panel shows a dash. A
confident 0 W or 0 RPM would be a lie.
"""
import argparse
import ctypes
import fcntl
import glob
import json
import os
from pathlib import Path
import shutil
import signal
import sqlite3
import subprocess
import tempfile
import threading
import time

_state_home = os.environ.get('XDG_STATE_HOME', '')
STATE = (Path(_state_home) if os.path.isabs(_state_home) else Path.home() / '.local/state') / 'gpu-pulse'
LINKS = {'repo': 'https://github.com/nixfred/pulse',
         'author': 'https://nixfred.com'}

# ---- NVML ----------------------------------------------------------------

NVML_SUCCESS = 0
NVML_TEMPERATURE_GPU = 0
# nvmlClockType_t: GRAPHICS=0, SM=1, MEM=2, VIDEO=3. SM is 1, not 0. On current
# cards GRAPHICS is a deprecated alias reporting the same number (verified
# here: both 900 MHz current, 3090 max), so the wrong constant was invisible,
# which is exactly why it needed checking against the ABI rather than the eye.
NVML_CLOCK_SM = 1
NVML_CLOCK_MEM = 2
NVML_PCIE_UTIL_TX = 0
NVML_PCIE_UTIL_RX = 1

# nvmlClocksThrottleReason bits, in bit order.
THROTTLE_BITS = (
    (1 << 0, 'idle', 'Idle'),
    (1 << 1, 'appClocks', 'Application clock setting'),
    (1 << 2, 'swPowerCap', 'Power cap'),
    (1 << 3, 'hwSlowdown', 'Hardware slowdown'),
    (1 << 4, 'syncBoost', 'Sync boost'),
    (1 << 5, 'swThermal', 'Thermal (software)'),
    (1 << 6, 'hwThermal', 'Thermal (hardware)'),
    (1 << 7, 'hwPowerBrake', 'Power brake'),
    (1 << 8, 'displayClock', 'Display clock setting'),
)
# An idle card is not being held back, and the two "this is how it was
# configured" reasons are facts about the setup rather than constraints. Only
# the rest count as the GPU actually being held down.
THROTTLE_BENIGN = frozenset(('idle', 'appClocks', 'displayClock'))


class _Memory(ctypes.Structure):
    _fields_ = [('total', ctypes.c_ulonglong), ('free', ctypes.c_ulonglong),
                ('used', ctypes.c_ulonglong)]


class _Utilization(ctypes.Structure):
    _fields_ = [('gpu', ctypes.c_uint), ('memory', ctypes.c_uint)]


class _ProcInfo(ctypes.Structure):
    _fields_ = [('pid', ctypes.c_uint), ('usedGpuMemory', ctypes.c_ulonglong),
                ('gpuInstanceId', ctypes.c_uint), ('computeInstanceId', ctypes.c_uint)]


class _ProcUtil(ctypes.Structure):
    _fields_ = [('pid', ctypes.c_uint), ('timeStamp', ctypes.c_ulonglong),
                ('smUtil', ctypes.c_uint), ('memUtil', ctypes.c_uint),
                ('encUtil', ctypes.c_uint), ('decUtil', ctypes.c_uint)]


class _Violation(ctypes.Structure):
    _fields_ = [('referenceTime', ctypes.c_ulonglong),
                ('violationTime', ctypes.c_ulonglong)]


class Nvml(object):
    """A hand-rolled NVML binding.

    Deliberately not pynvml: it is not installed here, Omarchy plugins run on
    the system python with no virtualenv, and asking someone to pip install a
    package to see a bar readout is not a reasonable trade for five numbers.
    """

    def __init__(self):
        self.lib = None
        self.handles = []
        self.reason = ''

    def start(self):
        try:
            lib = ctypes.CDLL('libnvidia-ml.so.1')
        except OSError:
            self.reason = 'no NVIDIA driver on this machine'
            return False
        if lib.nvmlInit_v2() != NVML_SUCCESS:
            self.reason = 'NVML is present but would not initialise'
            return False
        self.lib = lib
        count = ctypes.c_uint()
        if lib.nvmlDeviceGetCount_v2(ctypes.byref(count)) != NVML_SUCCESS:
            self.reason = 'NVML would not count devices'
            return False
        for index in range(count.value):
            handle = ctypes.c_void_p()
            if lib.nvmlDeviceGetHandleByIndex_v2(index, ctypes.byref(handle)) == NVML_SUCCESS:
                self.handles.append(handle)
        return bool(self.handles)

    def stop(self):
        try:
            if self.lib is not None:
                self.lib.nvmlShutdown()
        except OSError:
            pass
        self.handles = []

    def _u32(self, name, handle, *args):
        fn = getattr(self.lib, name, None)
        if fn is None:
            return None
        value = ctypes.c_uint()
        rc = fn(handle, *(list(args) + [ctypes.byref(value)]))
        return value.value if rc == NVML_SUCCESS else None

    def _u64(self, name, handle, *args):
        fn = getattr(self.lib, name, None)
        if fn is None:
            return None
        value = ctypes.c_ulonglong()
        rc = fn(handle, *(list(args) + [ctypes.byref(value)]))
        return value.value if rc == NVML_SUCCESS else None

    def _text(self, name, handle, size=96):
        fn = getattr(self.lib, name, None)
        if fn is None:
            return ''
        buf = ctypes.create_string_buffer(size)
        rc = fn(handle, buf, size)
        return buf.value.decode('utf-8', 'replace') if rc == NVML_SUCCESS else ''

    def driver(self):
        buf = ctypes.create_string_buffer(80)
        if self.lib and self.lib.nvmlSystemGetDriverVersion(buf, 80) == NVML_SUCCESS:
            return buf.value.decode('utf-8', 'replace')
        return ''

    def sample(self, handle):
        util = _Utilization()
        ok = self.lib.nvmlDeviceGetUtilizationRates(handle, ctypes.byref(util)) == NVML_SUCCESS
        mem = _Memory()
        mem_ok = self.lib.nvmlDeviceGetMemoryInfo(handle, ctypes.byref(mem)) == NVML_SUCCESS

        power = self._u32('nvmlDeviceGetPowerUsage', handle)
        limit = self._u32('nvmlDeviceGetEnforcedPowerLimit', handle)
        mask = self._u64('nvmlDeviceGetCurrentClocksThrottleReasons', handle) or 0
        reasons = [key for bit, key, _ in THROTTLE_BITS if mask & bit]
        total = mem.total if mem_ok else None
        used = mem.used if mem_ok else None

        return {
            'vendor': 'nvidia',
            'name': self._text('nvmlDeviceGetName', handle) or 'NVIDIA GPU',
            'busyPct': util.gpu if ok else None,
            'memIoPct': util.memory if ok else None,
            'memTotal': total,
            'memUsed': used,
            'memUsedPct': None if not total else round(used / float(total) * 100.0, 1),
            'tempC': self._u32('nvmlDeviceGetTemperature', handle,
                               ctypes.c_int(NVML_TEMPERATURE_GPU)),
            'powerW': None if power is None else round(power / 1000.0, 2),
            'powerLimitW': None if limit is None else round(limit / 1000.0, 2),
            'clockSmMhz': self._u32('nvmlDeviceGetClockInfo', handle,
                                    ctypes.c_int(NVML_CLOCK_SM)),
            'clockMemMhz': self._u32('nvmlDeviceGetClockInfo', handle,
                                     ctypes.c_int(NVML_CLOCK_MEM)),
            'clockSmMaxMhz': self._u32('nvmlDeviceGetMaxClockInfo', handle,
                                       ctypes.c_int(NVML_CLOCK_SM)),
            # Unsupported on this laptop. Null, so the panel shows a dash.
            'fanPct': self._u32('nvmlDeviceGetFanSpeed', handle),
            'pstate': self._u32('nvmlDeviceGetPerformanceState', handle),
            'pcieGen': self._u32('nvmlDeviceGetCurrPcieLinkGeneration', handle),
            'pcieWidth': self._u32('nvmlDeviceGetCurrPcieLinkWidth', handle),
            'pcieTxKbs': self._u32('nvmlDeviceGetPcieThroughput', handle,
                                   ctypes.c_int(NVML_PCIE_UTIL_TX)),
            'pcieRxKbs': self._u32('nvmlDeviceGetPcieThroughput', handle,
                                   ctypes.c_int(NVML_PCIE_UTIL_RX)),
            'encoderPct': self._encoder(handle),
            'throttleMask': mask,
            'throttleReasons': reasons,
            'throttleActive': [r for r in reasons if r not in THROTTLE_BENIGN],
            'violations': self._violations(handle),
        }

    def _encoder(self, handle):
        fn = getattr(self.lib, 'nvmlDeviceGetEncoderUtilization', None)
        if fn is None:
            return None
        util = ctypes.c_uint()
        period = ctypes.c_uint()
        rc = fn(handle, ctypes.byref(util), ctypes.byref(period))
        return util.value if rc == NVML_SUCCESS else None

    def _violations(self, handle):
        """Raw power and thermal violation counters, cumulative since boot.

        Stored raw and turned into a rate by `throttle_rate()` below. Read as a
        total this counter says the card has been power-throttled for 236,519
        seconds, which is true and useless: it is a laptop GPU that has been
        at its 40 W cap since boot. The CPU domain shipped exactly that bug
        once (fixed in 02e0613) and it is not shipping again here.
        """
        fn = getattr(self.lib, 'nvmlDeviceGetViolationStatus', None)
        if fn is None:
            return {}
        out = {}
        for label, policy in (('power', 0), ('thermal', 1)):
            status = _Violation()
            if fn(handle, ctypes.c_int(policy), ctypes.byref(status)) == NVML_SUCCESS:
                out[label] = {'violationNs': status.violationTime,
                              'referenceNs': status.referenceTime}
        return out

    def processes(self, handle):
        """Per-process VRAM, and per-process SM% where the driver offers it."""
        out = {}
        for name in ('nvmlDeviceGetComputeRunningProcesses_v3',
                     'nvmlDeviceGetGraphicsRunningProcesses_v3'):
            fn = getattr(self.lib, name, None)
            if fn is None:
                continue
            count = ctypes.c_uint(0)
            fn(handle, ctypes.byref(count), None)
            # Headroom, then one retry: processes can appear between asking how
            # many there are and reading them, and NVML answers that with
            # INSUFFICIENT_SIZE rather than a truncated list, which threw the
            # whole table away for a cycle.
            rows = None
            for slack in (8, 64):
                room = max(count.value, 4) + slack
                arr = (_ProcInfo * room)()
                got = ctypes.c_uint(room)
                if fn(handle, ctypes.byref(got), arr) == NVML_SUCCESS:
                    rows = (arr, min(got.value, room))
                    break
            if rows is None:
                continue
            arr, found = rows
            kind = 'graphics' if 'Graphics' in name else 'compute'
            for i in range(found):
                entry = arr[i]
                if not entry.pid:
                    continue
                row = out.setdefault(entry.pid, {'pid': entry.pid, 'kind': kind,
                                                 'memBytes': 0, 'smPct': None})
                row['memBytes'] = max(row['memBytes'], int(entry.usedGpuMemory))

        fn = getattr(self.lib, 'nvmlDeviceGetProcessUtilization', None)
        if fn is not None:
            count = ctypes.c_uint(0)
            fn(handle, None, ctypes.byref(count), ctypes.c_ulonglong(0))
            room = max(count.value, 4) + 8
            arr = (_ProcUtil * room)()
            got = ctypes.c_uint(room)
            # Samples from the last second only; older ones describe a process
            # that may already be gone.
            since = ctypes.c_ulonglong(int((time.time() - 1.0) * 1e6))
            if fn(handle, arr, ctypes.byref(got), since) == NVML_SUCCESS:
                for i in range(min(got.value, room)):
                    entry = arr[i]
                    if not entry.pid:
                        continue
                    row = out.setdefault(entry.pid, {'pid': entry.pid, 'kind': 'compute',
                                                     'memBytes': 0, 'smPct': None})
                    row['smPct'] = entry.smUtil
        return list(out.values())


# ---- sysfs ---------------------------------------------------------------

def read_text(path):
    try:
        with open(path) as handle:
            return handle.read().strip()
    except (OSError, ValueError):
        return ''


def read_int(path):
    try:
        return int(read_text(path))
    except ValueError:
        return None


def drm_cards(vendor):
    return [card for card in sorted(glob.glob('/sys/class/drm/card[0-9]'))
            if read_text(os.path.join(card, 'device/vendor')) == vendor]


def intel_cards():
    """Intel render nodes, with whichever gt layout the driver uses.

    i915 exposes card/gt/gt<N>/, xe exposes card/device/tile<N>/gt<N>/. Both are
    looked for because Arrow Lake ships with either depending on the kernel; on
    this machine it is i915.
    """
    cards = []
    for card in drm_cards('0x8086'):
        gts = sorted(glob.glob(os.path.join(card, 'gt/gt[0-9]')))
        if not gts:
            gts = sorted(glob.glob(os.path.join(card, 'device/tile[0-9]/gt[0-9]')))
        if gts:
            cards.append({'path': card, 'gts': gts})
    return cards


def sysfs_driver(device):
    link = os.path.join(device, 'driver')
    if not os.path.islink(link):
        return ''
    try:
        return os.path.basename(os.path.realpath(link))
    except OSError:
        return ''


def drm_pdev(card):
    """PCI bus address (e.g. 0000:06:00.0) for a /sys/class/drm/cardN entry."""
    device = os.path.join(card, 'device')
    try:
        return os.path.basename(os.path.realpath(device))
    except OSError:
        return ''


def intel_sample(card, previous):
    """Busy from the complement of rc6 deep-idle residency, plus gt clocks."""
    now = time.time()
    render = card['gts'][0]
    rc6 = read_int(os.path.join(render, 'rc6_residency_ms'))
    state = {'rc6': rc6, 'ts': now}

    busy = None
    if previous and previous.get('rc6') is not None and rc6 is not None:
        wall_ms = (now - previous['ts']) * 1000.0
        idle_ms = rc6 - previous['rc6']
        # A negative delta means the counter wrapped or the module reloaded.
        if wall_ms > 0 and idle_ms >= 0:
            busy = round(max(0.0, min(100.0, (1.0 - idle_ms / wall_ms) * 100.0)), 1)

    tiles = [{'gt': os.path.basename(gt),
              'mhz': read_int(os.path.join(gt, 'rps_act_freq_mhz')),
              'maxMhz': read_int(os.path.join(gt, 'rps_max_freq_mhz'))}
             for gt in card['gts']]

    return {
        'vendor': 'intel',
        'name': 'Intel integrated graphics',
        'driver': sysfs_driver(os.path.join(card['path'], 'device')) or 'i915',
        'pdev': drm_pdev(card['path']),
        'drmPath': card['path'],
        'busyPct': busy,
        'busyMethod': 'rc6 residency',
        'clockSmMhz': tiles[0]['mhz'] if tiles else None,
        'clockSmMaxMhz': tiles[0]['maxMhz'] if tiles else None,
        'tiles': tiles,
        # An integrated GPU has no memory of its own; it spends system RAM,
        # which the RAM domain already reports honestly.
        'memTotal': None, 'memUsed': None, 'memUsedPct': None,
        'tempC': None, 'powerW': None, 'powerLimitW': None,
        'throttleReasons': [], 'throttleActive': [], 'violations': {},
    }, state


def amd_is_apu(device):
    """True when amdgpu's gpu_metrics table is an APU layout.

    The 4-byte header is {u16 structure_size, u8 format_revision, u8
    content_revision}. Format 1 is the discrete-card table; 2 and 3 are the
    APU tables (kgd_pp_interface.h). ant's Strix Halo reads 3.0, vic's iGPU
    2.1. An unreadable table answers False, which keeps the old VRAM-only
    reading rather than inventing a bigger budget.
    """
    try:
        with open(os.path.join(device, 'gpu_metrics'), 'rb') as stream:
            header = stream.read(4)
    except OSError:
        return False
    return len(header) == 4 and header[2] >= 2


def amd_sample(card):
    """amdgpu's documented sysfs ABI.

    Verified 2026-09-19 on vic's integrated Radeon (the second GPU beside an
    RTX 4050): busy 22%, 512 MiB of VRAM at 89.8%, 47 C, 11.28 W. Note that
    `product_name` comes back empty there, which is why the name falls back.
    """
    device = os.path.join(card, 'device')
    hwmon = (sorted(glob.glob(os.path.join(device, 'hwmon/hwmon*'))) or [None])[0]
    temp = power = None
    if hwmon:
        raw = read_int(os.path.join(hwmon, 'temp1_input'))
        temp = None if raw is None else round(raw / 1000.0)
        raw = read_int(os.path.join(hwmon, 'power1_average'))
        power = None if raw is None else round(raw / 1000000.0, 2)
    total = read_int(os.path.join(device, 'mem_info_vram_total'))
    used = read_int(os.path.join(device, 'mem_info_vram_used'))
    vram_total, vram_used = total, used
    gtt_total = gtt_used = None
    unified = amd_is_apu(device)
    if unified:
        # An APU's "VRAM" is only the BIOS carve-out (512 MiB on vic, 2 GiB on
        # ant's Strix Halo). Past it the driver keeps allocating from GTT, which
        # is system RAM the GPU maps, so a model that fills the carve-out is
        # nowhere near the wall. Verified 2026-10-31 on ant: Ollama held the
        # 2 GiB carve-out at 96% with 13 of 30 GiB of GTT used, and Pulse sat
        # on "VRAM FULL" for good. The budget that actually refuses the next
        # load is carve-out plus GTT, so that is what is reported.
        gtt_total = read_int(os.path.join(device, 'mem_info_gtt_total'))
        gtt_used = read_int(os.path.join(device, 'mem_info_gtt_used'))
        if None not in (total, used, gtt_total, gtt_used):
            total, used = total + gtt_total, used + gtt_used
    return {
        'vendor': 'amd',
        'name': read_text(os.path.join(device, 'product_name')) or 'AMD graphics',
        'driver': sysfs_driver(device) or 'amdgpu',
        'pdev': drm_pdev(card),
        'drmPath': card,
        'busyPct': read_int(os.path.join(device, 'gpu_busy_percent')),
        'memTotal': total,
        'memUsed': used,
        # Both readings required. `(used or 0)` here turned an unreadable file
        # into a confident '0.0% VRAM used', which is the one thing this
        # module promises never to do.
        'memUsedPct': (None if not total or used is None
                       else round(used / float(total) * 100.0, 1)),
        'memUnified': unified,
        'vramTotal': vram_total, 'vramUsed': vram_used,
        'gttTotal': gtt_total, 'gttUsed': gtt_used,
        'tempC': temp,
        'powerW': power,
        'powerLimitW': None,
        'clockSmMhz': None, 'clockSmMaxMhz': None,
        'throttleReasons': [], 'throttleActive': [], 'violations': {},
    }


# ---- runtime power management ----------------------------------------------
# A hybrid laptop's discrete GPU powers itself down when nothing is using it
# (PCI runtime D3). Holding NVML open, or asking it for numbers every three
# seconds, counts as using it, so this collector used to keep the card awake
# and spend battery on a readout that said "idle" (issue #11).
#
# The PCI function's `power/runtime_status` is plain sysfs, and reading it does
# not wake the card. So the order of operations is: look there first, and only
# talk to NVML when that cannot wake anything. While the card sleeps NVML stays
# closed (no /dev/nvidia* held), and when the card is awake but idle the
# collector closes NVML too and waits for the card to suspend. If it never
# does, something else is holding it up and polling costs nothing extra, so
# sampling resumes, backing off longer each time the wait turns out useless.
#
# Cards with runtime PM off (`power/control` = on, which is what desktops have)
# are "unmanaged": nothing here applies and they behave exactly as before.
PCI_ROOT = '/sys/bus/pci/devices'
ASLEEP_STATES = frozenset(('suspended', 'suspending'))


def nvidia_functions():
    """sysfs directories of NVIDIA display functions driven by `nvidia`.

    Class 0x03xxxx leaves out the card's HDMI-audio function (0x0403), which
    suspends on its own schedule: on the machine this was written on it reads
    `suspended` while the GPU beside it reads `active`. Requiring the `nvidia`
    driver leaves out a card handed to vfio-pci for a VM, or running nouveau,
    where there is no NVML session to hold open in the first place.
    """
    found = []
    for dev in sorted(glob.glob(os.path.join(PCI_ROOT, '*'))):
        if read_text(os.path.join(dev, 'vendor')) != '0x10de':
            continue
        if not read_text(os.path.join(dev, 'class')).startswith('0x03'):
            continue
        if os.path.basename(os.path.realpath(os.path.join(dev, 'driver'))) != 'nvidia':
            continue
        found.append(dev)
    return found


def power_state():
    """What the NVIDIA cards' runtime power management says, from sysfs only.

    mode is 'unmanaged' (no such card, or runtime PM is off for one of them),
    'asleep' (every card suspended or suspending: do not ask NVML anything) or
    'awake'. An unreadable status counts as awake, which is the old behaviour.
    """
    funcs = nvidia_functions()
    out = {'mode': 'unmanaged', 'count': len(funcs), 'delayS': None}
    if not funcs:
        return out
    states = []
    delays = []
    for dev in funcs:
        if read_text(os.path.join(dev, 'power/control')) != 'auto':
            return out
        states.append(read_text(os.path.join(dev, 'power/runtime_status')))
        # Not every driver exposes this (it errors with EIO on the machine this
        # was written on), so it only ever lengthens the wait.
        delay = read_int(os.path.join(dev, 'power/autosuspend_delay_ms'))
        if delay and delay > 0:
            delays.append(delay / 1000.0)
    out['mode'] = 'asleep' if all(s in ASLEEP_STATES for s in states) else 'awake'
    out['delayS'] = max(delays) if delays else None
    return out


class Doze(object):
    """When to stop asking a card questions so that it can power down.

    live     NVML open, sampled every tick.
    waiting  NVML closed, card still awake; given time to suspend.
    asleep   Card suspended; sysfs only.

    All times are monotonic seconds passed in by the caller, so the policy can
    be tested without sleeping.
    """
    IDLE_AFTER = 12.0    # seconds of idle readings before letting go (4 samples)
    SETTLE = 30.0        # how long a released card gets to suspend
    HOLDOFF = 300.0      # first pause after a wait that did not work
    HOLDOFF_MAX = 3600.0

    def __init__(self):
        self.phase = 'live'
        self.idle_since = None
        self.released_at = 0.0
        self.quiet_until = 0.0
        self.holdoff = self.HOLDOFF

    def unmanaged(self):
        self.phase = 'live'
        self.idle_since = None

    def asleep(self):
        self.phase = 'asleep'
        self.idle_since = None
        self.quiet_until = 0.0
        self.holdoff = self.HOLDOFF

    def awake(self, now, delay_s):
        """The card is awake. 'wait' keeps NVML closed this tick, 'sample' opens it."""
        if self.phase == 'asleep':
            # Somebody else woke it. Look at once, and treat it as busy until
            # twelve quiet seconds say otherwise.
            self.phase = 'live'
            self.idle_since = None
        if self.phase == 'waiting':
            if now - self.released_at < max(self.SETTLE, 3 * (delay_s or 0)):
                return 'wait'
            # Still awake with nobody asking it anything: another process holds
            # it up. Polling cannot make that worse, so go back to polling, and
            # do not try again for a while (longer each time it fails).
            self.phase = 'live'
            self.idle_since = None
            self.quiet_until = now + self.holdoff
            self.holdoff = min(self.HOLDOFF_MAX, self.holdoff * 2)
        return 'sample'

    def observe(self, idle, now):
        """After a sample: True when NVML should be closed now."""
        if not idle:
            self.idle_since = None
            return False
        if self.idle_since is None:
            self.idle_since = now
        if now < self.quiet_until or now - self.idle_since < self.IDLE_AFTER:
            return False
        self.phase = 'waiting'
        self.released_at = now
        self.idle_since = None
        return True


DOZE = Doze()


def asleep_card(prior):
    """A suspended card, described without asking it anything.

    Busy is 0 because a card that is powered down is not working, which is a
    fact rather than a reading. Everything that would need a question stays
    null so the panel shows a dash, not an invented 0 W or 0 C.
    """
    prior = prior or {}
    return {
        'vendor': 'nvidia', 'name': prior.get('name') or 'NVIDIA GPU',
        'asleep': True, 'busyPct': 0.0,
        'memTotal': prior.get('memTotal'), 'memUsed': None, 'memUsedPct': None,
        'tempC': None, 'powerW': None, 'powerLimitW': None,
        'clockSmMhz': None, 'clockSmMaxMhz': None, 'pstate': None,
        'throttleReasons': [], 'throttleActive': [], 'violations': {},
    }


# ---- assembly ------------------------------------------------------------

NVML = Nvml()
NVML_READY = False
# True while NVML is closed on purpose (card asleep, or being let go to sleep),
# as opposed to closed because there is no driver.
NVML_PAUSED = False
LAST_DRIVER = ''
INTEL = []
AMD = []
# When the hardware list was last rebuilt, and how often it may be rebuilt while
# nothing has been found.
LAST_SCAN = 0.0
RESCAN_AFTER = 30.0
# Consecutive samples where NVML claimed to have a card but every reading came
# back empty. That is what a driver reload looks like from in here: the handles
# are stale, so the panel would show a live recorder with nothing but dashes.
NVML_BLANKS = 0
BLANKS_BEFORE_REINIT = 5


def discover_hardware():
    """(Re)build the list of GPUs this machine has.

    Deliberately not done once at import. This runs as a user service that can
    start before the NVIDIA module is loaded, and a single failed init at boot
    would otherwise mean "no NVIDIA driver on this machine" until someone
    restarted the unit by hand. It is also how a driver reload is recovered
    from, since the device handles do not survive one.
    """
    global INTEL, AMD, LAST_SCAN
    pause_nvml()
    # A sleeping card must not be woken just to find out it exists; the first
    # sample opens NVML once the card is awake.
    if DOZE.phase == 'live' and power_state()['mode'] != 'asleep':
        open_nvml()
    INTEL = intel_cards()
    AMD = drm_cards('0x1002')
    LAST_SCAN = time.time()
    return NVML_READY or DOZE.phase != 'live' or bool(INTEL) or bool(AMD)


def open_nvml():
    global NVML, NVML_READY, NVML_PAUSED, NVML_BLANKS
    NVML = Nvml()
    NVML_READY = NVML.start()
    NVML_PAUSED = False
    NVML_BLANKS = 0


def pause_nvml():
    """Close NVML so no /dev/nvidia* stays open, remembering that it was on purpose."""
    global NVML, NVML_READY, NVML_PAUSED
    if NVML_READY:
        NVML.stop()
    NVML = Nvml()
    NVML_READY = False
    NVML_PAUSED = True


discover_hardware()


def throttle_rate(card, previous_card):
    """Seconds of violation per minute, from two cumulative readings.

    The counters only mean something as a difference. A machine that was
    power-capped for an hour this morning is not being throttled now, and the
    total cannot tell those apart. The live reason mask is the corroboration:
    a rate with no reason currently lit is history, not a constraint, which is
    the same rule the disk domain learned when io_uring waits were inflating
    pressure with no drive to back them up.
    """
    out = {}
    now = card.get('violations') or {}
    was = (previous_card or {}).get('violations') or {}
    for label, current in now.items():
        before = was.get(label)
        if not before:
            continue
        span_ns = current.get('referenceNs', 0) - before.get('referenceNs', 0)
        viol_ns = current.get('violationNs', 0) - before.get('violationNs', 0)
        if span_ns <= 0 or viol_ns < 0:
            continue
        out[label] = round(min(60.0, viol_ns / float(span_ns) * 60.0), 2)
    return out


def nvidia_cards(previous, now):
    """The NVIDIA cards for this tick, asking NVML only when that cannot wake one."""
    global LAST_DRIVER
    prior = [c for c in ((previous or {}).get('cards') or []) if c.get('vendor') == 'nvidia']
    power = power_state()
    if power['mode'] == 'asleep':
        DOZE.asleep()
        pause_nvml()
        return [asleep_card(prior[i] if i < len(prior) else None)
                for i in range(power['count'])]
    managed = power['mode'] == 'awake'
    if managed:
        if DOZE.awake(now, power['delayS']) == 'wait':
            if prior:
                # Released and waiting for it to suspend: say what we last knew.
                return [dict(c, dozing=True) for c in prior]
            DOZE.unmanaged()  # nothing to show, so look
    else:
        DOZE.unmanaged()
    if NVML_PAUSED:
        open_nvml()
    cards = []
    if NVML_READY:
        LAST_DRIVER = NVML.driver()
        idle = True
        for handle in NVML.handles:
            card = NVML.sample(handle)
            cards.append(card)
            if card.get('busyPct') != 0 or NVML.processes(handle):
                idle = False
        if managed and DOZE.observe(idle, now):
            pause_nvml()
    return cards


def sample_cards(previous):
    """Every GPU, discrete first: it is the one that runs out and holds work up."""
    previous = previous or {}
    cards = []
    intel_state = {}

    for index, card in enumerate(nvidia_cards(previous, time.monotonic())):
        card['id'] = 'nvidia:%d' % index
        card['discrete'] = True
        cards.append(card)
    for index, path in enumerate(AMD):
        card = amd_sample(path)
        card['id'] = 'amd:%d' % index
        # An AMD APU uses unified memory (carve-out + GTT) and is integrated,
        # not discrete; only discrete Radeon cards should claim discrete status.
        card['discrete'] = not bool(card.get('memUnified'))
        cards.append(card)
    for index, card_paths in enumerate(INTEL):
        key = 'intel:%d' % index
        card, state = intel_sample(card_paths, (previous.get('intelState') or {}).get(key))
        card['id'] = key
        card['discrete'] = False
        intel_state[key] = state
        cards.append(card)

    prior = {c.get('id'): c for c in (previous.get('cards') or [])}
    for card in cards:
        card['throttleRate'] = throttle_rate(card, prior.get(card.get('id')))
        limit = card.get('powerLimitW')
        draw = card.get('powerW')
        card['powerPct'] = (None if not limit or draw is None
                            else round(min(100.0, draw / limit * 100.0), 1))
        top = card.get('clockSmMaxMhz')
        cur = card.get('clockSmMhz')
        card['clockPct'] = (None if not top or cur is None
                            else round(min(100.0, cur / float(top) * 100.0), 1))
    return cards, intel_state


def metrics(previous=None):
    global NVML_BLANKS
    ts = time.time()
    monotonic = time.monotonic()
    # Nothing found last time: the driver may have arrived since. Cheap, and
    # only while the answer is still "no GPU".
    if not (NVML_READY or NVML_PAUSED or INTEL or AMD) and ts - LAST_SCAN > RESCAN_AFTER:
        discover_hardware()
    cards, intel_state = sample_cards(previous)
    # A card that answers nothing at all, repeatedly, is a stale handle rather
    # than an idle GPU: an idle GPU still reports its memory and temperature.
    if NVML_READY:
        blank = [c for c in cards if c.get('vendor') == 'nvidia'
                 and c.get('busyPct') is None and c.get('memTotal') is None]
        NVML_BLANKS = NVML_BLANKS + 1 if blank else 0
        if NVML_BLANKS >= BLANKS_BEFORE_REINIT:
            discover_hardware()
            cards, intel_state = sample_cards(previous)

    # The headline card is the discrete one if there is one. On a laptop the
    # integrated GPU is what draws the screen, but the discrete card is what
    # runs out of memory and what work waits on.
    primary = next((c for c in cards if c.get('discrete')), cards[0] if cards else {})

    return {
        'ts': ts,
        'monotonic': monotonic,
        # Warm on the second pass: the Intel busy figure is a delta and the
        # throttle rate needs two readings before either means anything.
        'warm': bool(previous),
        'present': bool(cards),
        'reason': '' if cards else (NVML.reason or 'no GPU found on this machine'),
        'vendor': primary.get('vendor', ''),
        'name': primary.get('name', ''),
        'driver': LAST_DRIVER if primary.get('vendor') == 'nvidia' else (primary.get('driver') or LAST_DRIVER),
        'busyPct': primary.get('busyPct'),
        'memUsedPct': primary.get('memUsedPct'),
        'memUsed': primary.get('memUsed'),
        'memTotal': primary.get('memTotal'),
        'memUnified': bool(primary.get('memUnified')),
        'vramUsed': primary.get('vramUsed'),
        'vramTotal': primary.get('vramTotal'),
        'gttUsed': primary.get('gttUsed'),
        'gttTotal': primary.get('gttTotal'),
        'tempC': primary.get('tempC'),
        'powerW': primary.get('powerW'),
        'powerLimitW': primary.get('powerLimitW'),
        'powerPct': primary.get('powerPct'),
        'clockSmMhz': primary.get('clockSmMhz'),
        'clockSmMaxMhz': primary.get('clockSmMaxMhz'),
        'clockPct': primary.get('clockPct'),
        'fanPct': primary.get('fanPct'),
        'encoderPct': primary.get('encoderPct'),
        'pstate': primary.get('pstate'),
        'throttleReasons': primary.get('throttleReasons', []),
        'throttleActive': primary.get('throttleActive', []),
        'throttleRate': primary.get('throttleRate', {}),
        # Suspended (the collector is not asking it anything), or released and
        # waiting for it to suspend. Both are on purpose, see Doze.
        'asleep': bool(primary.get('asleep')),
        'dozing': bool(primary.get('dozing')),
        'primaryId': primary.get('id', ''),
        'cards': cards,
        'intelState': intel_state,
        'count': len(cards),
    }


# ---- history -------------------------------------------------------------

def db_open():
    db = sqlite3.connect(STATE / 'history.sqlite3', timeout=5)
    db.execute('PRAGMA journal_mode=WAL')
    db.execute('CREATE TABLE IF NOT EXISTS samples (ts REAL PRIMARY KEY, busy REAL, temp REAL, mem REAL, power REAL, boot TEXT)')
    return db


def record(db, m):
    db.execute('INSERT OR REPLACE INTO samples VALUES (?,?,?,?,?,?)',
               (m['ts'], m.get('busyPct'), m.get('tempC'), m.get('memUsedPct'),
                m.get('powerW'), read_text('/proc/sys/kernel/random/boot_id')))
    db.execute('DELETE FROM samples WHERE ts < ?', (m['ts'] - 7 * 86400,))
    db.commit()


def history(db, seconds, now=None):
    now = time.time() if now is None else now
    bucket = max(15, seconds / 240)
    # Boot is part of each bucket; never draw a line across a reboot.
    rows = db.execute(
        'SELECT MIN(ts), AVG(busy), MAX(busy), AVG(NULLIF(temp, 0)), MAX(mem), COUNT(*), boot '
        'FROM samples WHERE ts>=? AND ts<=? GROUP BY CAST(ts/? AS INTEGER), boot ORDER BY MIN(ts)',
        (now - seconds, now, bucket)).fetchall()
    return {'seconds': seconds, 'bucket': bucket, 'now': now, 'points': rows,
            'count': sum(r[5] for r in rows), 'peak': max((r[2] or 0 for r in rows), default=0)}


def atomic(name, value):
    path = STATE / name
    payload = json.dumps(value, separators=(',', ':'), ensure_ascii=True, allow_nan=False)
    fd, filename = tempfile.mkstemp(prefix='.' + name + '.', suffix='.tmp', dir=STATE)
    tmp = Path(filename)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            stream.write(payload)
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)


# ---- demand-driven process scanning ---------------------------------------
# Reading which processes hold VRAM means asking NVML per card and then reading
# /proc for each pid to name it. It is far cheaper than the CPU domain's walk,
# but it is still work with exactly one consumer: the hogs tab. The panel
# refreshes `want-processes` while that tab is on screen; a stale marker means
# nobody is looking and the scan is skipped.
WANT_PROCESSES = STATE / 'want-processes'
WANT_TTL = 30


def processes_wanted():
    try:
        return time.time() - WANT_PROCESSES.stat().st_mtime < WANT_TTL
    except OSError:
        return False


def process_name(pid, proc_root='/proc'):
    name = read_text('%s/%d/comm' % (proc_root, pid))
    if not name:
        return ''
    # A command line says far more than the comm for the things that hold VRAM:
    # "llama-server" alone does not say which model is resident.
    try:
        with open('%s/%d/cmdline' % (proc_root, pid), 'rb') as handle:
            parts = [p.decode('utf-8', 'replace') for p in handle.read().split(b'\0') if p]
    except OSError:
        parts = []
    detail = ''
    for index, part in enumerate(parts):
        if part in ('-m', '--model') and index + 1 < len(parts):
            detail = os.path.basename(parts[index + 1])
            break
    return name if not detail else name + '  ·  ' + detail


def process_start(pid, proc_root='/proc'):
    """Start time in clock ticks, the half of a process's identity that a
    recycled PID cannot forge."""
    try:
        with open('%s/%d/stat' % (proc_root, pid)) as handle:
            return handle.read().rpartition(')')[2].split()[19]
    except (OSError, IndexError):
        return ''


_DRM_SIZE_UNITS = {
    '': 1, 'b': 1,
    'kib': 1024, 'mib': 1024 ** 2, 'gib': 1024 ** 3, 'tib': 1024 ** 4,
    'kb': 1000, 'mb': 1000 ** 2, 'gb': 1000 ** 3, 'tb': 1000 ** 4,
}


def parse_drm_size(raw):
    """Parse a DRM fdinfo memory value such as '2048 KiB', '2 MiB', or '0'."""
    parts = str(raw or '').strip().split()
    if not parts:
        return 0
    try:
        num = float(parts[0])
    except ValueError:
        return 0
    unit = parts[1].lower() if len(parts) > 1 else ''
    return int(max(0.0, num) * _DRM_SIZE_UNITS.get(unit, 1))


def parse_fdinfo(text):
    """Extract DRM client metadata, memory bytes, and engine times from fdinfo."""
    info = {}
    for line in str(text or '').splitlines():
        if not line.startswith('drm-'):
            continue
        key, sep, value = line.partition(':')
        if sep:
            info[key.strip()] = value.strip()
    if not info.get('drm-driver'):
        return None
    vram = parse_drm_size(info.get('drm-resident-vram') or info.get('drm-memory-vram') or info.get('drm-resident-vram0') or info.get('drm-memory-local0'))
    gtt = parse_drm_size(info.get('drm-resident-gtt') or info.get('drm-memory-gtt'))
    system = parse_drm_size(info.get('drm-resident-system') or info.get('drm-memory-system') or info.get('drm-total-system'))
    compute_ns = parse_drm_size(info.get('drm-engine-compute'))
    gfx_ns = parse_drm_size(info.get('drm-engine-gfx') or info.get('drm-engine-render'))
    return {
        'driver': info.get('drm-driver', ''),
        'pdev': info.get('drm-pdev', ''),
        'clientId': info.get('drm-client-id', ''),
        'vram': vram,
        'gtt': gtt,
        'system': system,
        'kind': 'compute' if compute_ns > 0 and gfx_ns == 0 else 'graphics',
    }


def _card_runtime_suspended(card):
    if card.get('asleep'):
        return True
    drm_path = card.get('drmPath')
    if not drm_path:
        return False
    return read_text(os.path.join(drm_path, 'device/power/runtime_status')) == 'suspended'


def drm_hogs(cards, proc_root='/proc'):
    """Per-process GPU memory for active AMD and Intel cards via kernel DRM fdinfo.

    Only called behind the demand-driven `want-processes` gate while the GPU
    hogs tab is open. Runtime-suspended cards are skipped so nothing wakes them.
    """
    by_pdev = {}
    by_driver = {}
    for card in cards or []:
        vendor = card.get('vendor')
        if vendor not in ('amd', 'intel') or _card_runtime_suspended(card):
            continue
        pdev = card.get('pdev')
        if pdev:
            by_pdev[pdev] = card
        drv = card.get('driver') or ('amdgpu' if vendor == 'amd' else 'i915')
        by_driver.setdefault(drv, card)
    if not by_pdev and not by_driver:
        return []

    seen_clients = set()
    totals = {}
    try:
        entries = os.listdir(proc_root)
    except OSError:
        return []
    for entry in entries:
        if not entry.isdigit():
            continue
        pid = int(entry)
        fd_dir = os.path.join(proc_root, entry, 'fd')
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue
        for fd_name in fds:
            try:
                target = os.readlink(os.path.join(fd_dir, fd_name))
            except OSError:
                continue
            if not target.startswith('/dev/dri/'):
                continue
            parsed = parse_fdinfo(read_text(os.path.join(proc_root, entry, 'fdinfo', fd_name)))
            if not parsed:
                continue
            # If fdinfo names a PCI device, require an exact match so a client
            # on a runtime-suspended or unrelated GPU is never attributed to a
            # different active card sharing the same driver.
            if parsed['pdev']:
                card = by_pdev.get(parsed['pdev'])
            else:
                card = by_driver.get(parsed['driver'])
            if card is None:
                continue
            # Multiple FDs in one process can alias the same DRM client; count once.
            if parsed['clientId']:
                client_key = (pid, card.get('id', ''), parsed['clientId'])
                if client_key in seen_clients:
                    continue
                seen_clients.add(client_key)
            if card.get('vendor') == 'amd':
                mem_bytes = parsed['vram'] + (parsed['gtt'] if card.get('memUnified') else 0)
            else:
                mem_bytes = parsed['vram'] + parsed['system']
            if mem_bytes <= 0:
                continue
            row_key = (pid, card.get('id', ''))
            acc = totals.setdefault(row_key, {'memBytes': 0, 'kind': 'graphics'})
            acc['memBytes'] += mem_bytes
            if parsed['kind'] == 'compute':
                acc['kind'] = 'compute'

    rows = []
    for (pid, card_id), acc in totals.items():
        name = process_name(pid, proc_root)
        if not name:
            continue
        rows.append({
            'pid': pid,
            'name': name,
            'start': process_start(pid, proc_root),
            'memBytes': acc['memBytes'],
            'smPct': None,
            'kind': acc['kind'],
            'card': card_id,
            'mine': owned_by_me(pid, proc_root),
        })
    return rows


def hogs(cards):
    rows = []
    if NVML_READY:
        for index, handle in enumerate(NVML.handles):
            card_id = 'nvidia:%d' % index
            for proc in NVML.processes(handle):
                pid = proc['pid']
                name = process_name(pid)
                if not name:
                    continue  # exited between the NVML call and reading /proc
                rows.append({
                    'pid': pid,
                    'name': name,
                    'start': process_start(pid),
                    'memBytes': proc['memBytes'],
                    'smPct': proc['smPct'],
                    'kind': proc['kind'],
                    'card': card_id,
                    'mine': owned_by_me(pid),
                })
    rows.extend(drm_hogs(cards))
    rows.sort(key=lambda r: (r['memBytes'], r['smPct'] or 0), reverse=True)
    return rows


def owned_by_me(pid, proc_root='/proc'):
    try:
        return os.stat('%s/%d' % (proc_root, pid)).st_uid == os.getuid()
    except OSError:
        return False


def daemon():
    with (STATE / 'collector.lock').open('w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        db = db_open()
        previous = None
        last_history = last_procs = 0
        was_wanted = False
        rows = []
        stop = threading.Event()
        def _stop(_sig, _frame):
            stop.set()
        signal.signal(signal.SIGTERM, _stop)
        signal.signal(signal.SIGINT, _stop)
        try:
            while not stop.is_set():
                start = time.monotonic()
                try:
                    m = metrics(previous)
                    if m['warm'] and m['present'] and start - last_history >= 15:
                        record(db, m)
                        atomic('history.json',
                               {str(s): history(db, s, m['ts']) for s in (3600, 86400, 604800)})
                        last_history = start
                    wanted = processes_wanted()
                    if wanted and (start - last_procs >= 9 or not was_wanted):
                        rows = hogs(m['cards'])
                        last_procs = start
                    elif not wanted:
                        rows = []
                    was_wanted = wanted
                    m['hogs'] = rows
                    if m['warm']:
                        atomic('snapshot.json', m)
                    previous = m
                except (OSError, sqlite3.Error, RuntimeError, ValueError) as e:
                    print('GPU Pulse: %s: %s' % (type(e).__name__, e), flush=True)
                stop.wait(max(0.2, 3 - (time.monotonic() - start)))
        finally:
            pause_nvml()
            db.close()


def focus(pid, start):
    """Bring a GPU process's window forward, through the CPU domain's router.

    The routing (herdr panes, tmux panes, Hyprland windows, browser
    subprocesses leading to their browser) is already written and already
    maintained one directory over. Copying 250 lines of it here would mean two
    copies to fix the next time a compositor changes its dispatch syntax.
    """
    try:
        import cpu_pulse
    except ImportError:
        raise RuntimeError('Window routing needs the CPU collector beside this one.')
    return cpu_pulse.focus(pid, start)


def visit(link):
    # The panel names a link, it never supplies a URL, so nothing reaching
    # xdg-open came from a snapshot or a process name.
    url = LINKS.get(link)
    if not url:
        raise RuntimeError('Unknown link.')
    if not shutil.which('xdg-open'):
        raise RuntimeError('No xdg-open on PATH. The address is ' + url)
    subprocess.Popen(['xdg-open', url], stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)
    return {'message': 'Handed ' + url + ' to your browser.'}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['daemon', 'snapshot', 'focus', 'visit'])
    parser.add_argument('args', nargs='*')
    parser.add_argument('--link', choices=sorted(LINKS))
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.action == 'daemon':
            STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
            daemon()
            return
        if args.action == 'snapshot':
            first = metrics()
            # Two passes: the Intel busy figure and the throttle rate are both
            # differences, and one reading cannot produce either.
            time.sleep(0.5)
            value = metrics(first)
            value['hogs'] = hogs(value['cards'])
        elif args.action == 'visit':
            value = visit(args.link)
        else:
            if len(args.args) != 2 or not args.args[0].isdigit():
                raise RuntimeError('focus needs a PID and a start time.')
            value = focus(int(args.args[0]), args.args[1])
        print(json.dumps(value))
    except Exception as e:
        print(json.dumps({'error': str(e)}))
        raise SystemExit(1)


if __name__ == '__main__':
    main()
