#!/usr/bin/env python3
"""Install Pulse: the merged CPU, RAM, Disk, Network and GPU widget.

Adapted from Disk Pulse's installer, which this plugin absorbed. The shape is
the same — validate first, keep a rollback copy, publish atomically, place the
widget through the running shell rather than by editing its config underneath
it — with two differences the merge forces:

  * the payload is a directory tree (Panel.qml plus sections/ and collectors/),
    not a flat list of files, so it is staged and swapped rather than copied
    file by file;
  * there are five user services, not one, because the collectors were
    deliberately left alone. Nothing about the merge touched how they record,
    so seven days of history survives it.
"""
from pathlib import Path
import datetime
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import time

PLUGIN_ID = 'nixfred.pulse'
UNITS = ('cpu-pulse.service', 'ram-pulse.service', 'disk-pulse.service', 'net-pulse.service',
         'gpu-pulse.service')
# Files and directories that make up a release. Anything else in the source
# tree (docs, .git, the generator) is not published.
PAYLOAD = ('manifest.json', 'Panel.qml', 'Model.js', 'README.md', 'sections', 'collectors')
# How long to give the shell's plugin scan before falling back to editing the
# layout file directly. The scan is a subprocess and IPC answers before it
# returns, so the first put after a rescan can honestly say "not ready".
PLACEMENT_TRIES = 6
# How many times to ask the shell to rescan before treating the answer as a
# warning. The publish a moment earlier made the shell rescan on its own, so
# the first attempt can land while it is still busy with that one.
RESCAN_TRIES = 5
# The four widgets this replaces. Leaving them enabled would put five bar
# entries up showing the same four readings.
SUPERSEDED = ('nixfred.cpu-pulse', 'nixfred.ram-pulse', 'nixfred.disk-pulse', 'nixfred.net-pulse')


def atomic_write(path, payload, mode):
    fd, name = tempfile.mkstemp(prefix='.' + path.name + '.', dir=path.parent)
    tmp = Path(name)
    try:
        with os.fdopen(fd, 'wb') as stream:
            os.fchmod(stream.fileno(), mode)
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)


def entry_id(entry):
    """The id of a layout entry, which the shell lets you write either way.

    A bare string is legal in bar.layout — the shell's own BarModel accepts it —
    so rejecting the file over one would refuse to install on a perfectly valid
    config.
    """
    if isinstance(entry, str):
        return entry
    if isinstance(entry, dict):
        return entry.get('id')
    return None


def update_layout(raw):
    data = json.loads(raw) if raw.strip() else {}
    if not isinstance(data, dict):
        raise ValueError('shell.json must contain an object at the top level.')
    bar = data.setdefault('bar', {})
    if not isinstance(bar, dict):
        raise ValueError('shell.json must contain an object at bar.')
    layout = bar.setdefault('layout', {})
    if not isinstance(layout, dict):
        raise ValueError('shell.json must contain an object at bar.layout.')
    for section in ('left', 'center', 'right'):
        entries = layout.setdefault(section, [])
        if not isinstance(entries, list):
            raise ValueError('bar.layout.' + section + ' must be an array.')
    widget = None
    for section in ('left', 'center', 'right'):
        entries = []
        for entry in layout[section]:
            if entry_id(entry) == PLUGIN_ID:
                # Keep the first position and any saved settings from later
                # duplicates. A string displays but cannot save inline edits.
                if widget is None:
                    widget = {'id': PLUGIN_ID}
                    entries.append(widget)
                if isinstance(entry, dict):
                    for key, value in entry.items():
                        widget.setdefault(key, value)
            else:
                entries.append(entry)
        layout[section] = entries
    if widget is None:
        layout['right'].append({'id': PLUGIN_ID})
    return (json.dumps(data, indent=2) + '\n').encode('utf-8')


def symlinked_ancestors(*paths):
    """Symlinks at or above each path, stopping below $HOME.

    Path.is_symlink() tests only the final component, so checking the files
    alone catches a symlinked shell.json while missing the far more common
    dotfiles layout where ~/.config or ~/.config/omarchy is itself the link
    into a tracked repo. $HOME itself is not checked: a symlinked home
    directory is a system choice, not an install destination the user picked.
    """
    home = Path.home()
    found = set()
    for path in paths:
        for candidate in (path, *path.parents):
            if candidate == home:
                break
            if candidate.is_symlink():
                found.add(str(candidate))
    return sorted(found)


def place_through_shell():
    """Ask the running shell to put the widget on the bar, in its own writer.

    The shell serialises every edit to shell.json through one mutator, so a
    placement made this way cannot race a setting another widget saves in the
    same second. put is the unattended verb: a widget already on the bar stays
    where its owner put it.
    """
    for _ in range(PLACEMENT_TRIES):
        try:
            result = subprocess.run(['omarchy-shell', 'shell', 'putBarWidget', PLUGIN_ID, '{"section": "right"}'],
                                    capture_output=True, text=True, timeout=10, check=False)
        except (OSError, subprocess.SubprocessError):
            return False
        answer = (getattr(result, 'stdout', '') or '').strip()
        if result.returncode == 0 and answer == 'ok':
            return True
        if answer != 'not ready':
            return False
        time.sleep(0.5)
    return False


def retire_superseded():
    """Turn off the four plugins this one replaces, without deleting them.

    Disabled rather than removed: their directories, their history and their
    own installers stay where they are, so going back is one enable away.
    """
    for plugin in SUPERSEDED:
        try:
            subprocess.run(['omarchy-shell', '-q', 'shell', 'setPluginEnabled', plugin, 'false'],
                           capture_output=True, timeout=10, check=False)
        except (OSError, subprocess.SubprocessError):
            break


def stage(source, staging):
    for name in PAYLOAD:
        path = source / name
        if not path.exists():
            raise RuntimeError('Missing install payload: ' + name)
        if path.is_dir():
            shutil.copytree(path, staging / name,
                            ignore=shutil.ignore_patterns('.*', '__pycache__', '*.part'))
        else:
            shutil.copy2(path, staging / name)


def adopt_working_tree(retired, dest, kept):
    """Move the entries a release does not own from the old tree into the new one.

    `omarchy plugin add` clones the plugin into the directory this installer
    publishes to, and the README's own `git clone` invites the same when it is
    run in place. Renaming the old tree aside and publishing a payload-only
    release over it deleted everything outside PAYLOAD: `.git` first, so the
    checkout had no history and no way back, then `docs/`, `tools/`,
    `CHANGELOG.md` and the installer itself.

    Entries the payload owns are left alone - those are the release. Anything
    else was the user's before this ran and still is.
    """
    if not retired.is_dir():
        return
    for entry in sorted(retired.iterdir()):
        if entry.name in PAYLOAD:
            continue
        target = dest / entry.name
        if target.exists() or target.is_symlink():
            raise FileExistsError(target)
        entry.rename(target)
        kept.append(entry.name)


def ask_shell_to_rescan():
    """Ask the running shell to rescan, and do not fail the install on a miss.

    The publish a moment ago replaced the plugin directory under a running
    shell, and the shell rescans by itself when that happens. An explicit
    rescan issued in the same second can catch it still busy and answer
    `omarchy-shell is not responding` - which used to raise out of main() and
    roll the whole install back *after* the units had been installed, enabled
    and started. The user was told the install did not complete on a machine
    where every part of it had.

    `shell.rescanPlugins` measures 0.6 s on an idle shell, so the collision,
    not the work, is what makes it miss. Retry it, and treat a final miss as a
    warning: the swap has happened, and the shell picks the new tree up either
    way.
    """
    for attempt in range(RESCAN_TRIES):
        try:
            result = subprocess.run(['omarchy-shell', 'shell', 'rescanPlugins'],
                                    capture_output=True, text=True, timeout=30, check=False)
        except (OSError, subprocess.SubprocessError):
            return False
        if result.returncode == 0:
            return True
        if attempt + 1 < RESCAN_TRIES:
            time.sleep(0.5 * (attempt + 1))
    return False


def main():
    source = Path(__file__).resolve().parent
    home = Path.home()
    config = home / '.config/omarchy/shell.json'
    dest = config.parent / 'plugins' / PLUGIN_ID
    units = home / '.config/systemd/user'
    linked = symlinked_ancestors(config, dest, units, *(units / unit for unit in UNITS))
    if linked:
        raise RuntimeError('Resolve symlinked install destinations explicitly '
                           'before installing: ' + ', '.join(linked))
    # Validate the layout before anything is published, so a broken file stops
    # the install rather than being discovered after the copy. A machine that
    # has never run the shell has no shell.json yet, which is a first install,
    # not an error.
    config.parent.mkdir(parents=True, exist_ok=True)
    raw = config.read_bytes() if config.exists() else b'{}'
    update_layout(raw)
    config_mode = stat.S_IMODE(config.stat().st_mode) & 0o777 if config.exists() else 0o644

    backups = home / '.local/state/omarchy/backups'
    backups.mkdir(parents=True, exist_ok=True)
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    backup = Path(tempfile.mkdtemp(prefix='pulse-' + stamp + '-', dir=backups))
    if config.exists():
        shutil.copy2(config, backup / 'shell.json')
    if dest.exists():
        shutil.copytree(dest, backup / 'plugin', symlinks=True)
    for unit in UNITS:
        if (units / unit).exists():
            shutil.copy2(units / unit, backup / unit)

    def unit_state(verb, unit):
        return subprocess.run(['systemctl', '--user', verb, '--quiet', unit],
                              capture_output=True, timeout=10, check=False).returncode == 0

    def restore_service(verb, unit=None):
        cmd = ['systemctl', '--user', verb] + ([unit] if unit else [])
        try:
            subprocess.run(cmd, timeout=30, check=True)
        except (OSError, subprocess.SubprocessError) as exc:
            print('Could not restore service state:', exc)

    was_enabled = {u for u in UNITS if unit_state('is-enabled', u)}
    was_active = {u for u in UNITS if unit_state('is-active', u)}
    # Unique names leave interrupted installations untouched. Keep the old
    # release until both the collectors and the bar are configured.
    dest.parent.mkdir(parents=True, exist_ok=True)
    transaction = Path(tempfile.mkdtemp(prefix='.' + PLUGIN_ID + '.', dir=dest.parent))
    staging = transaction / 'incoming'
    retired = transaction / 'previous'
    adopted, written, activated = [], [], []
    published = False
    try:
        staging.mkdir()
        stage(source, staging)
        if dest.exists():
            dest.rename(retired)
        staging.rename(dest)
        published = True
        adopt_working_tree(retired, dest, adopted)
        units.mkdir(parents=True, exist_ok=True)
        for unit in UNITS:
            payload = dest / 'collectors' / unit
            text = payload.read_text()
            # These units began life in the four plugins Pulse replaces, and
            # their ExecStart still named those directories. On a machine that
            # never had them — every new install — all four collectors would
            # fail to start and every domain would read "recorder offline".
            # The path is rewritten here as well as in the file, so an edited
            # or stale unit cannot reintroduce it.
            domain = unit.split('-')[0]
            text = re.sub(r'ExecStart=\S+ \S*%h/\.config/omarchy/plugins/\S+?/' + domain + r'_pulse\.py',
                          'ExecStart=/usr/bin/python3 %h/.config/omarchy/plugins/' + PLUGIN_ID
                          + '/collectors/' + domain + '_pulse.py', text)
            if (PLUGIN_ID + '/collectors/' + domain + '_pulse.py') not in text:
                raise RuntimeError('Could not point ' + unit + ' at this plugin\'s collector.')
            atomic_write(units / unit, text.encode('utf-8'),
                         stat.S_IMODE(payload.stat().st_mode) & 0o777)
            written.append(unit)
        subprocess.run(['systemctl', '--user', 'daemon-reload'], check=True, timeout=30)
        for unit in UNITS:
            subprocess.run(['systemctl', '--user', 'enable', unit], check=True, timeout=30)
            activated.append(unit)
            subprocess.run(['systemctl', '--user', 'restart', unit], check=True, timeout=30)
        if not ask_shell_to_rescan():
            print('The shell did not answer a rescan; it rescans the published tree '
                  'on its own, so this is a notice rather than a failure.')
        # The bar layout goes through the shell whenever the shell is there to
        # take it. Without a shell (a headless install, a first boot) the file
        # is edited directly, re-read at the moment of writing so a setting
        # saved while the files were being copied is kept.
        placed = place_through_shell()
        current = config.read_bytes() if config.exists() else b'{}'
        layout = json.loads(current.strip() or b'{}').get('bar', {}).get('layout', {})
        matches = [entry for key in ('left', 'center', 'right') for entry in layout.get(key, [])
                   if entry_id(entry) == PLUGIN_ID]
        if not placed or len(matches) > 1 or (matches and isinstance(matches[0], str)):
            atomic_write(config, update_layout(current), config_mode)
        retire_superseded()
    except Exception:
        print('Install failed. Backup:', backup, 'Staging area:', transaction)
        for unit in activated:
            if unit not in was_active:
                restore_service('stop', unit)
            if unit not in was_enabled:
                restore_service('disable', unit)
        # A partial adoption must return every moved entry, even a broken
        # symlink. Leave the transaction intact if any rename itself fails.
        for name in adopted:
            (dest / name).rename(retired / name)
        if published:
            dest.rename(staging)
        if retired.exists():
            retired.rename(dest)
        for unit in written:
            saved = backup / unit
            if saved.exists():
                shutil.copy2(saved, units / unit)
            else:
                (units / unit).rename(transaction / unit)
        if written:
            restore_service('daemon-reload')
            for unit in activated:
                if unit in was_active:
                    restore_service('restart', unit)
        print('Previous plugin and unit files restored.')
        raise
    shutil.rmtree(transaction)
    if adopted:
        print('Kept, not published over: ' + ', '.join(adopted))
    print('Installed Pulse. Backup: ' + str(backup))


if __name__ == '__main__':
    main()
