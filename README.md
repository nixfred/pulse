<div align="center">

# Pulse

**Find the bottleneck from one Omarchy bar icon.**

Compare CPU, RAM, disk, network and GPU pressure. Open the busiest resource to see what changed.

<img src="docs/img/v1.6/overview.png" width="1000" alt="Pulse highlighting a hot processor beside the five live resource histories">

*Screenshots use simulated readings and an example theme.*

## [nixfred.com](https://nixfred.com)

[![nixfred.com](https://img.shields.io/badge/nixfred.com-4fc9d6?style=for-the-badge&logoColor=white)](https://nixfred.com)
[![More Omarchy plugins](https://img.shields.io/badge/more%20Omarchy%20plugins-0d1a26?style=for-the-badge)](https://omarchy.nixfred.com)

[![Omarchy](https://img.shields.io/badge/Omarchy-plugin-00d3f2?style=flat-square)](https://omarchy.org)
[![Quickshell](https://img.shields.io/badge/Quickshell-QML-5e81ac?style=flat-square)](https://quickshell.org)
[![Version](https://img.shields.io/github/manifest-json/v/nixfred/pulse?style=flat-square&label=version&color=4fc9d6)](CHANGELOG.md)
[![License](https://img.shields.io/badge/license-MIT-a3be8c?style=flat-square)](LICENSE)

</div>

---

## Start with Overview

Left-click Pulse. The left side names the highest pressure reading and explains
it. Open the dashboard from there or click any resource row, including its chart.
The five rows stay in the same order. Compare one hour, 24 hours or seven days
without changing the time range inside a dashboard.

In **Auto**, the bar follows the highest pressure among resources you haven't
snoozed. A small margin prevents rapid switching between similar readings.
A higher alert level or an offline recorder takes priority immediately.
When every resource is snoozed, the bar follows the overall leader again.
On a horizontal bar the chip identifies the resource. The short line below
the reading shows its unit and status. For example, **LIMIT** on the CPU
chip means the processor is throttling. Hover for the full description.

## Inspect the evidence

Open **Constraints** to see the resources ranked by pressure. Select one to keep
it in view as the readings change. **Follow highest** resumes automatic selection.
Setup information stays visible without competing for the top spot.

![Pressure ranking and the selected processor readings](docs/img/v1.6/constraints.png)

| Domain | What it watches |
|---|---|
| **CPU** | sustained load, saturated threads, package temperature, scheduler pressure, power profile, throttling events |
| **RAM** | free headroom, pages swapped to disk, memory pressure, full stalls, compressed swap held in RAM |
| **Disk** | free space on the followed filesystem, drive busy time, I/O pressure, full I/O stalls, drive temperature, SMART warnings and wear |
| **Network** | route out, internet round trip, packet loss, Wi-Fi signal, gateway round trip |
| **GPU** | video memory in use, sustained load, temperature, and whether the driver is currently holding the card back |

## Choose the bar readout

Right-click the bar icon or click **Bar** to choose from 23 live readouts.
Picking one pins that resource and its metric. Choose **Auto** to follow pressure
again. Snoozing affects Auto only. Overview always shows the overall leader.

![Bar chooser with all 23 readings and snooze controls](docs/img/v1.6/modes.png)

## Dashboards

[Processor dashboard](docs/img/v1.6/cpu.png) · [Network dashboard](docs/img/v1.6/net.png) · [Recorder status](docs/img/v1.6/about.png)

| Page | Tabs |
|---|---|
| **CPU** | Overview · CPU hogs · Processor lab · About |
| **RAM** | Overview · RAM hoarders · Memory lab · About |
| **Disk** | Overview · Disk hogs · Storage lab · About |
| **Network** | Overview · Wi-Fi · Interfaces · Talkers · Data · Network lab · About |
| **GPU** | Overview · GPU hogs · Graphics lab · About |

## Settings

Choose each resource's default metric without changing the current bar source.
You can also toggle animation, high pressure alerts and RAM grouping.
**Followed disk** opens the filesystem selector.

![Settings with five columns of live values](docs/img/v1.6/settings.png)

Settings live in the widget's own `shell.json` entry, namespaced per domain
(`cpu.displayMode`, `ram.groupByApp`, `disk.mountpoint`, `gpu.displayMode`, `barSource`), so the
five no longer compete for the same keys.

---

## Install

`omarchy plugin add` clones the widget. It does not start the collectors.
Without the installer every domain reads "recorder offline".

```bash
omarchy plugin add https://github.com/nixfred/pulse.git
python3 ~/.config/omarchy/plugins/nixfred.pulse/install.py
```

You can also install from a local checkout.

```bash
git clone https://github.com/nixfred/pulse.git
cd pulse
python3 install.py
```

The installer publishes the plugin atomically, installs and starts the five
collector services, puts the widget on the right of your bar, and disables the
four plugins it replaces without deleting them.

After upgrading an existing widget, run `omarchy-restart-shell` to reload cached QML.

Requires [Omarchy](https://omarchy.org) with Quickshell, and `python3`.

---

## Navigation

Use `1` through `9` to jump to a page, or `←` and `→` to switch pages.
`Esc` dismisses a Wi-Fi prompt or the chooser first, then closes the panel.
Controls stay on screen. Long lists such as network interfaces, hardware
threads and detailed readings scroll within their own space.

## IPC

```bash
omarchy-shell nixfred.pulse open
omarchy-shell nixfred.pulse show net              # jump to a domain
omarchy-shell nixfred.pulse showTab net 1         # domain, then sub-tab
omarchy-shell nixfred.pulse constraints           # the ranking
omarchy-shell nixfred.pulse modes                 # the readout chooser
omarchy-shell nixfred.pulse pin auto              # icon follows the constraint
omarchy-shell nixfred.pulse pin cpu               # or pin it
omarchy-shell nixfred.pulse snooze cpu 15         # mute cpu from auto for 15 min (0 clears)
omarchy-shell nixfred.pulse display cpu 2         # that domain's readout
omarchy-shell nixfred.pulse historyRange ram 86400
omarchy-shell nixfred.pulse status                # all five, as JSON
```

`status` nests each domain's original status object under its key, so anything
that scraped one of the four plugins needs only to reach one level deeper.

---

## How it works

`Panel.qml` hosts the bar, keyboard navigation and nine pages.
`sections/Constraints.js` scores live snapshots on a shared scale.
The five Python collectors run as independent user services. They keep
seven days of detailed samples and up to five years of hourly network
usage. Process tables request extra collection only while visible.

Run `python3 -m unittest discover -s tests` from a checkout. The model
tests use Bun or Node.js when available. The installer tests run against
temporary directories with mocked service calls.

## Versions

The panel footer, About, the bar tooltip and `omarchy-shell nixfred.pulse status`
read the version from `manifest.json`. Each release has a matching tag and
[change log entry](CHANGELOG.md).

---

## Credits

Pulse grew out of four plugins.

- [CPU Pulse](https://github.com/nixfred/omacpu)
- [RAM Pulse](https://github.com/nixfred/ram.plugin.omarchy)
- [Disk Pulse](https://github.com/nixfred/disk.pulse)
- [Net Pulse](https://github.com/nixfred/omanet.plugin.omarchy)

Built for [Omarchy](https://omarchy.org) by [Nix](https://nixfred.com).

## → [nixfred.com](https://nixfred.com)

More Omarchy plugins: **[omarchy.nixfred.com](https://omarchy.nixfred.com)**

MIT.
