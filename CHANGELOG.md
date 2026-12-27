# Changelog

The version lives in `manifest.json`. Every release bumps it, adds an entry
here, and is tagged `vX.Y.Z`: a fix bumps the patch, a new capability the minor.

## 1.6.2 - 2026-12-26

- Shortened the second line on horizontal bars. CPU throttling shows LIMIT in
  the theme's warning or urgent color. The tooltip and IPC keep the full alert.
- Pinned readings keep their metric and numeric values keep their units.

## 1.6.1 - 2026-12-26

### Changed
- The horizontal bar takes less room. Values keep their precision, units such as GiB move below the number, and OK marks a clear reading. Hover for the full status. Warnings and pinned metrics stay visible.

## 1.6.0 - 2026-12-20

### Changed
- Overview identifies the highest pressure reading and opens the associated dashboard. Five rows keep their positions as readings change. Compare the last hour, day or week without changing individual dashboard ranges.
- Constraints ranks all five resources. Select one to inspect every reading, including setup details. Settings and the right-click chooser group the 23 live readouts by resource.
- Shared navigation, buttons and keyboard focus follow the shell theme. The panel fits shorter screens and keeps long lists inside their own areas.

### Fixed
- Auto switches immediately across alert levels. Missing or out-of-date samples, unavailable drives and filtered ping probes no longer masquerade as live pressure. About now reports GPU recorder status.
- Pin and mode save together. Wi-Fi input clears when dismissed, hidden dashboards stop requesting process scans, and invalid navigation keeps the current page.
- History preserves peak write, upload and latency readings. Network usage accounts for actual poll timing, default interface changes and retried samples. Changing routes discards probe results for the old path.
- Upgrades preserve settings from duplicate layout entries. Failed publication restores the original checkout and service files, including when a first install fails.

## 1.5.1 - 2026-12-18

### Fixed
- **Power profile changes now persist in Omarchy's AC/battery state file.**
  `cpu_pulse.py` switched `ActiveProfile` over D-Bus without updating
  `$XDG_STATE_HOME/omarchy/powerprofiles/{ac,battery}`, so the next boot
  (`omarchy-powerprofiles-init`) or AC/battery transition reverted to whatever
  stale profile was saved there. Profile actions now update the matching `ac` or
  `battery` state file via `UPower.OnBattery` over `busctl` (still zero
  `powerprofilesctl` calls).

## 1.5.0 - 2026-12-12

### Added
- **Domain snooze (15m / 1h / clear) across Bar, Chooser, Constraints, Overview, and IPC.**
  Temporarily mute a noisy domain (long compile, backup, or model pull) from
  auto-switching onto the bar icon without pinning another domain permanently.
  Snooze controls sit directly inside each domain's header row on the right-click
  Chooser and Constraints pages, surface a `SNOOZED` badge on Overview, and
  expose `omarchy-shell nixfred.pulse snooze <domain> <minutes>`.
- **Subtle bar accent pulse on HIGH (`0.85`) crossing while closed.**
  When any non-snoozed domain crosses from below `0.85` to `>= 0.85` while the
  panel is closed, the bar entry runs a brief 6-second themed border pulse and
  clears on open (toggleable under `Settings → The Bar Icon`, no desktop popup spam).
- **Dynamic "last hour" mover line on Overview.**
  Replaces the static Overview footer sentence with a live readout of whichever
  domain moved most over the last hour (CPU busy, RAM climbed, disk busy or
  throughput, internet latency or download, GPU busy or VRAM), or a quiet summary
  when all five stayed calm.
- **Filesystem runway forecast (`full in ~Nd`).**
  Computes an OLS linear fill slope over 7-day (or 24-hour) capacity history with
  strict span (`>= 6h`), slope (`>= 0.08%/day`), and `R² >= 0.45` gates so flat
  disks and transient downloads stay silent while steadily filling filesystems
  surface `full in ~Nd` on Disk Overview and the Overview Disk card.
- **Disk history tracks the configured mountpoint.**
  `disk_pulse.py` now records per-mount capacity samples (`mount_samples` table,
  7-day retention) alongside `/` and reads `follow-mount` written by `DiskSection`
  so switching the followed mount updates the history trace and runway within 3s.
- **AMD and Intel GPU process table via kernel DRM `fdinfo`.**
  `gpu_pulse.py` now lists per-process VRAM/GTT/system GPU memory for active AMD
  and Intel cards behind the same demand-driven `want-processes` gate as NVIDIA,
  deduplicating shared `drm-client-id` file descriptors and skipping runtime-suspended
  cards so nothing wakes a sleeping dGPU.
- **One-click "Open portal" button on Network Overview.**
  Appears on the Network hero card only when connectivity is `portal` or `limited`,
  launching NetworkManager's configured `[connectivity] uri` (or a safe HTTP
  fallback) via `xdg-open` through `net_pulse.py portal`.

## 1.4.1 - 2026-12-12

### Fixed
- **False captive portal alert on `unknown` connectivity (`sections/Constraints.js`).**
  NetworkManager reports `unknown` when connectivity checks are disabled or before
  the first check completes. `Constraints.net()` now raises `captive` (`NETWORK · PARTIAL`)
  only for `portal`, `limited`, and `none`, matching `NetModel.healthLabel()`.
- **ICMP timeout sentinels skewing median latency (`sections/Constraints.js`).**
  `median()` now drops negative timeout sentinels (`-1`) emitted by `net_pulse.py`
  so dropped packets cannot drag median RTT artificially toward zero.
- **ICMP-filtered paths falsely pinning `NETWORK · LOSS` (`sections/Constraints.js`).**
  Packet loss stays live on genuinely lossy links (including idle Wi-Fi), but is
  discounted to informational when contradicted by clean TCP flow (`<1%` retransmits
  at active segment rates) or full HTTP connectivity with 100% ICMP block.
- **RAM history chart plotting zram fill as disk swap (`collectors/ram_pulse.py`,
  `sections/RamSection.qml`, `sections/RamHistoryGraph.qml`).**
  `record()` now computes disk-backed swap percentage excluding `zram` devices,
  matching `Constraints.js`, and labels the history trace `Disk swap` while keeping
  the live `SWAP + ZRAM` card unchanged.
- **Static EFI stub partitions falsely triggering `DISK · LOW SPACE` (`sections/Constraints.js`).**
  `othermount` now ignores `/boot/efi`, `/efi`, and non-`/boot` firmware volumes
  under 512 MiB while continuing to monitor `/boot` (including `vfat` `/boot` ESPs
  used on Omarchy).
- **Percent-encoded plugin paths breaking actions and version badges (`Panel.qml`,
  `sections/*Section.qml`).**
  All helper script paths and `manifest.json` `FileView` paths now pass through
  `decodeURIComponent(...)`.
- **Non-absolute `XDG_STATE_HOME` divergence (`sections/CpuModel.js`, `NetModel.js`,
  `GpuModel.js`, and sections).**
  CPU, Network, and GPU sections now enforce the same leading-`/` check as Disk,
  RAM, and all five Python collectors.
- **Thermal zone fallback priority (`collectors/cpu_pulse.py`).**
  When hwmon does not report a package temperature, `temperatures()` now prefers
  `x86_pkg_temp` / `cpu-thermal` over lower-numbered `acpitz` motherboard zones.
- **IPv6 link-local gateway pings (`collectors/net_pulse.py`).**
  `ping_target()` now preserves `%zone` identifiers, attaches `%<iface>` for bare
  `fe80::` gateways, and passes `--` before the target in `ping`.
- **History graph hover bounds and GPU axis clarity (`sections/*HistoryGraph.qml`,
  `sections/GpuSection.qml`).**
  All history graphs now bounds-check `hoverIndex` through `hoverPoint` (fixing a
  transient undefined-index race in `RamHistoryGraph.qml`), and `GpuHistoryGraph`
  now uses a unitless 0–100 axis with a `temp (°C)` legend matching CPU.
- **Honest network disclosure on About (`sections/AboutPage.qml`).**
  Updated the `LEAVES THE BOX` card to note local-only telemetry with the ICMP
  ping probe and opt-in public IP check.

## 1.4.0 - 2026-12-10

### Added
- **Cockpit visual polish across Overview, Constraints, Chooser and header.**
  - Crisp ECG telemetry mark and live `v1.4.0` version badge in the panel
    header, alongside a dynamic non-overflowing verdict pill.
  - Live per-domain status LED dots on every domain tab (`CPU`, `RAM`, `Disk`,
    `Network`, `GPU`) plus a quiet `5/5 live · up ...` vital readout in the nav
    bar.
  - Upgraded Overview cards with directional tint washes, non-blocking
    `HoverHandler` lift (preserving sparkline hover inspection), `PINNED` /
    `BOTTLENECK` / `ON BAR` / `OFFLINE` badges, calibrated 0–1 pressure bars,
    and framed scope wells.
  - Subtle vertical gradient area fills and luminous endpoint halos under all
    five history traces (`CPU`, `RAM`, `Disk`, `Network`, `GPU`).
  - Five-domain comparative severity strip at the top of Constraints, clickable
    right into each domain.
  - Right-click Chooser now right-aligns live values in its trailing column so
    every readout scans cleanly.
  - Direct keyboard page jump (`1`–`9`) in addition to `←` / `→` and `Esc`
    (automatically suspended while typing a Wi-Fi passphrase).
  - Powered-down D3 standby visuals for sleeping hybrid GPUs (`GpuChip` standby
    crescent, `POWERED DOWN` health status, informational `asleep (D3)` row in
    Constraints), plus unified carve-out + GTT hints on AMD APUs.

### Performance
- **Net Pulse talker scanning is now demand-driven.** `net_pulse.py` previously
  ran `ss -tunpH`, walked `/proc`, and called `hyprctl clients -j` every 9 s
  even while the panel was closed, making it the busiest of the five daemons.
  It now follows the same `want-processes` contract as the other four
  collectors and scans only while the Talkers or Network lab tab is open.
- **Remote mount probes are cached for 30 seconds.** `disk_pulse.py` no longer
  spawns `statvfs` threads against every NFS, CIFS, rclone and SSHFS mount
  every 3 seconds, letting `x-systemd.idle-timeout` automounts breathe and
  preventing shutdown hangs in uninterruptible sleep.

### Fixed
- **GPU theme palette and action handling** (`sections/GpuSection.qml`):
  - `paletteFile` pointed at `~/.config/omarchy/current/theme/colors.toml`
    (which does not exist) instead of
    `~/.local/state/omarchy/current/theme/colors.toml`, stranding the GPU ramp
    on built-in defaults across theme switches.
  - `StdioCollector` parsed `text()` as a function instead of the `text` string
    property, silently breaking focus status replies and auto-close on click.
  - Hero `GpuChip` no longer animates while hidden on non-Overview tabs; the
    stale timer now matches the 3 s interval and reloads when offline; PCIe
    link now reads the primary card instead of always `cards[0]`.
- **Overview sparkline hover crosshairs** (`CpuHistoryGraph`,
  `RamHistoryGraph`, `GpuHistoryGraph`, `DiskHistoryGraph`, `NetHistoryGraph`):
  hover coordinate math and crosshair heights hardcoded the full-axis gutter
  even when `axesVisible` was false on Overview, shifting crosshairs by 38 px.
  `GpuHistoryGraph` also skips the endpoint dot when the latest busy sample is
  null.
- **Overview text overflow and row width math** (`sections/OverviewPage.qml`):
  long verdicts (such as `CLEAR PATH TO THE INTERNET`) and constraint labels
  could bleed over the start of the sparkline, and the row width miscounted
  spacing gaps. All labels are now width-bounded with elision and exact gap
  math.
- **Network section fixes** (`sections/NetSection.qml`): removed a
  `ReferenceError` on tab change (`panel`/`scroller` out of scope), wired
  `manifest.json` fallback instead of a hardcoded version string, fixed a
  Wi-Fi toggle status message race, gave Wi-Fi stat tiles enough height so
  three lines never clip, and stopped About's `NetChip` from animating.
- **Installer edge cases** (`install.py`): a fresh install with no `shell.json`
  no longer crashes on fallback layout write, and `retire_superseded()` no
  longer aborts headless installs when `omarchy-shell` is absent.
- **Collector hardening across all five daemons**: clean `SIGTERM`/`SIGINT`
  shutdown closing SQLite WAL and NVML cleanly, `TimeoutStopSec=5` on
  `disk-pulse.service`, `os.path.isabs` checks on `XDG_STATE_HOME`, atomic
  `mkstemp` writes with `allow_nan=False`, `owned_socket()` verification on
  Herdr/tmux sockets, ping pipe/timeout reaping in `net_pulse.py`, AMD APUs
  marked integrated (`discrete: false`) instead of discrete, and kernel driver
  names reported for AMD/Intel cards.
- **Panel polish and copy consistency**: section-level `actionStatus` lines now
  expire after 8 seconds, `verdictPill` elides cleanly instead of overflowing
  its width, `CpuSection` guards null cpufreq fields and uses popup surface
  fill on hero/About chips, and `manifest.json`, `AboutPage.qml`,
  `RamSection.qml`, and `README.md` reflect all five domains accurately.
- **An AMD APU no longer reads "VRAM FULL" while most of its memory is free.**
  On an integrated Radeon, `mem_info_vram_*` is only the BIOS carve-out (512 MiB
  to a few GiB). The driver keeps allocating from GTT, system RAM the GPU maps,
  well past that point. On a Strix Halo running Ollama the carve-out sat at 96%
  with 13 of 30 GiB of GTT in use, so the bar locked onto "GPU · VRAM FULL" and
  stayed there. When amdgpu's `gpu_metrics` header says APU (format revision 2
  or 3; discrete cards report 1), video memory is now carve-out plus GTT. The
  split is kept as `vramTotal/vramUsed/gttTotal/gttUsed` with
  `memUnified: true`. Discrete cards and unreadable tables keep the VRAM-only
  reading. Tests: `tests/test_gpu_amd_memory.py`.
- **GPU Pulse no longer keeps a hybrid laptop's NVIDIA card awake** (#11,
  reported by diogochaves). The collector opened NVML once and kept
  `/dev/nvidiactl` and `/dev/nvidia0` open, then queried the card every three
  seconds, which is enough to stop runtime power management from ever
  suspending it. It now reads the card's `power/runtime_status` from sysfs first
  (reading it does not wake the card) and asks NVML nothing while it is
  `suspended` or `suspending`, with NVML closed. The panel shows the card as
  Asleep, with busy 0% and every other reading a dash rather than an invented
  number. When the card is awake but has been idle for twelve seconds with no
  process on it, the collector closes NVML and waits for it to suspend; if it
  does not within 30 seconds (or three times the driver's autosuspend delay,
  when it reports one), something else is holding it up, sampling resumes and the
  next attempt waits five minutes, doubling up to an hour. A card that is
  waking, busy or holding a process is sampled every tick as before.
- Cards with runtime power management off (`power/control` = `on`, the usual
  desktop setup), cards not bound to the `nvidia` driver (vfio-pci, nouveau)
  and machines with no NVIDIA PCI function are unchanged.
- Known limits: with several NVIDIA cards the policy applies to the group, so
  the cards are left alone only when all of them are suspended; and on a card
  that is awake and idle, a job that starts is noticed within about
  `IDLE_AFTER`/`SETTLE` seconds instead of three.

## 1.3.5 - 2026-10-04

### Fixed
- **A bad power-profile answer no longer replaces the last good profile.** An
  independent audit found that a JSON null became the name "None", and an
  exception from the reader could skip the cache refresh altogether. The
  collector now accepts only the three power-profiles-daemon profile names
  and treats reader failures as empty reads. It keeps the last good value and
  still refreshes the clock and change stamp, so an unavailable daemon is not
  polled on every sample. Regression tests cover bad answers, reader failures
  and the cache behaviour, including startup without a prior value.

## 1.3.4 - 2026-10-04

### Fixed
- **A failed power-profile read no longer blanks the chip.** When the read came
  back empty (busctl failed, the daemon was restarting, or the answer did not
  parse), the collector stored the empty string and the processor chip showed
  no profile for the whole of `PROFILE_TTL`. It now keeps the last profile it
  actually read and still refreshes the cache clock, so a daemon that is down
  is not polled on every sample. The idea came from a contributor's fix for the
  old `powerprofilesctl` abort, ported onto the busctl read. Thanks to Nathan
  Day, github.com/dadofsambonzuki, https://x.com/nathan_day (#7).

## 1.3.3 - 2026-10-03

### Fixed
- **The processor collector no longer leaves core dumps behind.** It read the
  power profile by running `powerprofilesctl get`, a PyGObject script that on
  Python 3.14 aborts about once in 18,000 runs when the interpreter finalises
  while a GDBus worker thread is still unreffing a proxy. Four crashes a day
  showed up in `coredumpctl` and in Omarchy Doctor's journal check. The
  collector now reads and sets the `ActiveProfile` D-Bus property with
  `busctl`, which answers in 4 ms and has no interpreter to tear down.

## 1.3.2 - 2026-09-19

### Fixed
Seven defects in the new GPU domain, found by an independent review of the code
(Kimi k3) and each verified here before it was touched.

- **The hardware list was decided once, at startup.** A user service can start
  before the NVIDIA module is loaded, and that single failed init meant "no
  NVIDIA driver on this machine" until someone restarted the unit by hand. The
  same staleness applied after a driver reload, where the handles do not
  survive and every reading silently became a dash on a recorder that still
  claimed to be live. Discovery is retried while nothing is found, and a card
  that answers nothing at all for five samples is re-initialised.
- **An AMD card whose memory-used file could not be read reported 0.0% VRAM.**
  A confident zero, which is the one thing this collector promises never to
  print. It now needs both halves of the fraction.
- **`NVML_CLOCK_SM` was 0, which is the GRAPHICS domain, not SM (1).** Invisible
  on current cards, where GRAPHICS is a deprecated alias returning the same
  number (verified: 900 MHz current, 3090 max on both), but wrong against the
  ABI.
- **A process holding memory on a second GPU was shown as a share of the first
  one's memory.** Hog percentages and bars now divide by the card the process is
  actually running on.
- **The PCIe tile printed `gen null x8`** when the link generation failed to read
  while the width succeeded. The power and clock hints had the same shape,
  showing "0% of a 40 W limit" when the draw itself was unreadable.
- **A failed utilisation reading drew a cliff to 0% busy** in the history graph.
  A reading the card never reported is a gap in the trace, not a zero.
- **A process table was thrown away for a cycle** when more processes appeared
  between asking NVML how many there were and reading them. It retries with
  more room instead.

## 1.3.1 - 2026-09-19

### Fixed
- The AMD reading path is no longer labelled untested. It was written from
  amdgpu's documented sysfs ABI with no AMD card to try it on; it has now been
  verified on a machine that has one (integrated Radeon beside an RTX 4050:
  busy, VRAM, temperature and power all correct). Such a card was showing
  "untested path" beside its name in the Every GPU list, which is no longer
  true.

## 1.3.0 - 2026-09-19

### Added
- **A fifth domain: GPU.** Everything the other four have. An Overview with a
  live die and a VRAM band, a GPU hogs tab, a Graphics lab, an About page, four
  bar readouts (busy, VRAM, temperature, power), constraint scoring on the same
  shared severity scale, seven days of history at the same three ranges, and a
  place in the auto-switching bar icon. The GPU can now take the icon when it is
  the thing holding the machine back.
- **NVIDIA cards are read through the driver's own library, not `nvidia-smi`.**
  A full sample measures 0.017 ms against 46-52 ms to fork that program, which
  is roughly 2,800x cheaper, and it also reports the enforced power limit that
  `nvidia-smi` leaves as N/A on this laptop. Intel and AMD cards are read from
  the kernel's own sysfs counters. Fields a card does not support come back as a
  dash rather than a confident zero: this laptop reports no fan speed.
- **Every GPU is listed, not just the first.** A laptop with a discrete card and
  an integrated one shows both; the discrete one leads the readings because it
  is the one that runs out of memory and holds work up.
- **The GPU hogs tab names what holds video memory**, with the model name pulled
  out of the command line, and the scan is demand-gated like the other process
  tables: nothing is walked unless that tab is open.

### Fixed
- The Constraints page laid its domains out in a single column, which needed
  1,042 px of a 960 px laptop screen once there were five. It now uses two
  columns and needs 757.

### Notes
- GPU throttle counters are cumulative since boot, and a laptop card sits at its
  board power limit essentially always, so the raw total reads as "throttled for
  days" on a perfectly healthy machine. It is scored as a rate, and only when
  the driver reports a reason right now. This is the same trap the CPU domain
  hit in 1.1.0 and the same corroboration rule the disk domain needed for #1.

## 1.2.0 - 2026-09-15

### Performance
- **The panel builds a dashboard when you open it, not on every click.** Every
  domain's whole dashboard, plus Overview, Constraints, Settings, About and the
  chooser, was constructed before anything appeared, and `visible: false` still
  builds the tree. Each domain's dashboard is now created the first time you
  open that domain and kept while you stay on it. Thanks to @jbronssin (#2).

### Fixed
- **The bar chips no longer paint a slab over a transparent bar.** Each chip
  filled itself with the bar's surface colour, which is invisible on a solid bar
  and a 26 px plate over the wallpaper on a transparent one; an inactive reading
  used a muted colour chosen to sit on that slab. The chips now read the bar's
  own ink and drop the fill when the bar is transparent. Thanks to
  @dadofsambonzuki (#3).
- **The installer no longer damages the directory it installs into.** Publishing
  deleted `.git`, `docs/`, `tools/`, `CHANGELOG.md` and the installer itself from
  a directory `omarchy plugin add` had cloned into; a failed swap could leave no
  plugin directory at all while reporting the previous release was still in
  place; and a missed rescan rolled back an install that had in fact completed.
  Thanks to @dadofsambonzuki (#4).
- **Columns follow the screen.** The panel now widens up to 2000 px on a large
  display instead of a fixed 1240, and the Wi-Fi rows and interface cards take
  their column count from the width they are given. Seven interface cards were
  stacking into rows that ran off a 5120x1440 screen.

## 1.1.1 — 2026-09-13

### Fixed
- **Pages no longer run past the bottom of the screen.** Measured on a
  1600×1000 display, six pages needed up to 1,697 px of a 960 px budget. The
  panel is now 1,240 px wide and uses that width instead of height: Settings is
  a 2×2 grid, the Wi-Fi list and the interface cards sit in columns, the
  thread grid and Storage-lab tiles spread to fill the card, and the hogs tables
  and Disk Overview are tighter. Every fixed page now fits. Nothing was removed.
  Only an open-ended list, such as a machine with many interfaces, may scroll.
- `status` reports `contentNeeded`, `availableHeight` and `availableWidth`, so a
  page that outgrows the screen can be caught by measurement rather than by eye.

## 1.1.0 — 2026-09-12

### Added
- **One auto-switching bar icon.** The icon becomes whichever of CPU, RAM, Disk
  and Network is currently the biggest constraint and names it, or reads
  ALL CLEAR when nothing is tight. It needs a clear lead before changing hands,
  and an offline recorder always takes it.
- **Constraints page.** All four domains ranked worst first on one shared 0–1
  severity scale, each reading with a value and a sentence on what it costs.
- **Right-click chooser.** Every readout across the four domains, priced against
  live values. Pick one to pin the icon, or Auto to release it.
- **nixfred.com byline** on the About page, the README and the announcement card.
- The version now leads the bar tooltip, and the README badge reads it straight
  from `manifest.json`.

### Performance
- Opening the panel no longer stalls the shell. The four Overview chips blurred
  their outline on the GUI thread at up to 69 ms per paint; the glow is now drawn
  with a few fading strokes. Worst GUI stall on open went from 768–848 ms to
  138–170 ms.
- The collectors no longer walk every process for the hogs tables unless that
  tab is open, and the CPU collector caches the power profile instead of forking
  `powerprofilesctl` every three seconds. Idle cost fell from 14.5% to 4.3% of a
  core.

### Fixed
- An idle drive was reported as critical because terminals waiting on io_uring
  (Ghostty) inflate `/proc/pressure/io`. I/O pressure now only counts when a drive
  agrees. (#1)
- Thermal throttle counters are cumulative since boot, so any machine that had
  ever throttled read as throttling forever. The collector now reports a smoothed
  rate.
- Pulse could not run without the four plugins it replaced: the systemd units
  pointed at their directories. They now run Pulse's own collectors.
- The bar entry could grow into the widget beside it. Captions are shorter and
  bounded, and a sizing loop that could drop the chip from the measured width is
  gone.
- The installer now rolls back if its second phase fails, handles a machine with
  no `shell.json` yet, and accepts bare-string layout entries.
- Swap was measured with zram folded in, zram's fields were misread, a binding
  loop flickered the panel width, the bar collapsed on vertical bars, and the
  About links could block the shell. All fixed, along with a dozen smaller
  defects from two independent reviews.

## 1.0.0 — 2026-09-11

- CPU Pulse, RAM Pulse, Disk Pulse and Net Pulse merged into one plugin, each
  keeping its full original dashboard behind its own page, with a new Overview
  and a merged Settings page.
