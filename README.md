# Disk Center

**Drive health • SMART attributes • Temperatures • Partitions • CrystalDiskMark-style benchmark**

Disk Center is a storage dashboard plugin for
[Serpantinum](https://serpantinum.dev). It adds a **Disks** tab to the settings
window with drive overview, SMART data, partition usage and a safe file-based
disk benchmark modelled after CrystalDiskInfo and CrystalDiskMark.

![Disk Center settings tab](preview.png)

English | [Russian](README.ru.md)

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Permissions and privacy](#permissions-and-privacy)
- [How it works](#how-it-works)
- [Benchmark reference](#benchmark-reference)
- [Settings reference](#settings-reference)
- [Data and files](#data-and-files)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [License and credits](#license-and-credits)

## Features

### Drive overview

- Detects internal NVMe, SATA and USB block devices from `/sys/block`.
- Drive selector summary shows model, serial number, firmware, capacity,
  interface and drive kind (NVMe / SSD / HDD / USB).
- Clean overview rows with values aligned on the right: **Drive health**
  (Good / Caution / Bad / Unknown), **Model**, **Interface**, **Capacity**,
  **Power on time**, **Total data read**, **Total data written** and
  **Life used**. Rows that require SMART data are hidden when the drive does
  not report it.
- NVMe health data: critical warning, composite temperature and sensors,
  available spare and spare threshold, percentage used, data units read and
  written, power-on hours, power cycles, controller busy time, unsafe
  shutdowns, media and data integrity errors, error log entries, warning and
  critical temperature time, self-test status and NVMe revision.
- ATA/SATA health data: self-assessment, failing attributes, bad sectors,
  temperature and the full SMART attribute table (ID, name, value, worst,
  threshold and raw value).
- SMART attributes section with the source (UDisks2 / smartctl), last update
  time and temperature sensors when reported.
- Partitions section built from native settings rows: device name, mount
  point, filesystem type and partition size on the left, used/free/total space
  aligned on the right in the same style as the overview values, and a thin
  usage bar underneath each mounted partition (highlighted in red at 90% or
  more). Unmounted partitions are listed too.
- Refresh button and a 30-second automatic refresh while the tab is open.
- USB flash drives without SMART are shown with an **Unknown** health state and
  explanatory text instead of an error.

### Disk benchmark

The benchmark follows the CrystalDiskMark layout but works only with a regular
file on a mounted filesystem. It never opens raw block devices and never needs
root.

| Test | Block size | Queue / threads | Access pattern |
| --- | --- | --- | --- |
| `SEQ1M Q8T1` | 1 MiB | 8 workers | Sequential read and write |
| `SEQ1M Q1T1` | 1 MiB | 1 worker | Sequential read and write |
| `RND4K Q32T16` | 4 KiB | 32 workers | Random read and write |
| `RND4K Q1T1` | 4 KiB | 1 worker | Random read and write |

- Test size: 64, 128, 256, 512 or 1024 MiB per test.
- Passes: 1, 3 or 5; the median of the passes is shown.
- Uses `O_DIRECT` when the filesystem supports it and marks the result as
  **direct I/O**. On filesystems that reject `O_DIRECT` it falls back to
  buffered I/O and drops the page cache before reads where possible.
- The temporary file is named `.diskcenter-bench.tmp` in the selected test
  directory and is removed when the run finishes, fails or is cancelled.
- Live status line with the current test, direction, progress, speed and a
  progress bar.
- **Cancel** stops the run and removes the temporary file.
- The last successful result is saved and restored next time the tab is
  opened (meta line, read/write table and elapsed time).
- Test target selector: only writable mounted filesystems belonging to the
  selected drive are offered. If the mount point itself is not writable by the
  user (for example `/`), Disk Center uses `~/.cache/disk-center-bench` on that
  same filesystem.

## Requirements

- Serpantinum **2.8.3** or newer.
- `python3` (standard library only) — required by the helper.
- `udisks2` (the `busctl` command) — recommended; provides NVMe and ATA SMART
  data without root through the system D-Bus `org.freedesktop.UDisks2`
  service.
- `smartmontools` (the `smartctl` command) — optional fallback when UDisks2 is
  not available or does not expose an interface for the drive.

When neither UDisks2 nor smartctl can read SMART, Disk Center still shows the
drive, partitions and benchmark. If both tools are missing, the Disks tab shows
a setup card with **Install** and **Recheck** buttons: Install prepares the
exact package-manager command for your system (pacman, apt, dnf, zypper or apk)
and, at your request, opens your terminal emulator with that fixed command.
You review the command and enter your password in the terminal; Disk Center
never invokes sudo or a package manager itself. Press **Recheck** after the
installation finishes. `smartctl` usually needs root for direct device access
unless the user has configured permissions; UDisks2 is the preferred
unprivileged path.

## Installation

1. Install the plugin (marketplace, folder or `serpantinum plugin link`).
2. Make sure `python3` is available. For SMART data without root, install
   `udisks2` (`sudo pacman -S udisks2` on Arch, `sudo apt install udisks2` on
   Debian/Ubuntu). Optionally install `smartmontools`. If both are missing, use
   the **Install** button on the Disks tab.
3. Grant the `exec` permission when Serpantinum asks for it.
4. Open **Settings → Plugins → Disks**.

```bash
serpantinum plugin install nathant.disk-center
serpantinum plugin validate .
```

Directly from this repository (unchecked):

```bash
serpantinum plugin install Nathant16/serpantinum-disk-center
```

## Permissions and privacy

| Permission | Why it is needed |
| --- | --- |
| `exec` | Runs `python3 helper/diskcenter_helper.py` and, when available, `busctl` / `smartctl` to read drive information and run the benchmark. For the optional Install dialog, `dependency-plan` only detects the package manager and terminal and prepares the command (runs nothing), and `install-dependency` starts the user's terminal emulator detached with that fixed command when the user clicks Open terminal; the terminal runs `sh -c` with the command and the user enters the password there. |

Programs used: `python3` (required), `busctl` (optional), `smartctl`
(optional), and the user's terminal emulator for the optional Install dialog.

- No network access, no telemetry, no update checks.
- The plugin reads `/sys/block`, `/sys/class/nvme`, `/proc/mounts` and queries
  UDisks2 over the system bus. It never writes outside the plugin data/run
  directories and the single benchmark temporary file described below.
- No root privileges are requested or required. The helper does not call
  `sudo`, does not change device settings, does not run SMART self-tests,
  sanitize or firmware operations.

## How it works

- **Devices**: block devices are enumerated from `/sys/block`; model, serial,
  firmware, sector sizes and partition layout are read from sysfs. UDisks2
  `Drive` properties enrich the names when available.
- **Temperatures**: hwmon `temp*_input` sensors under `/sys/class/nvme` and
  `/sys/block/<disk>/device/hwmon*`; duplicates are removed by real path.
- **SMART (preferred)**: `busctl --json=short` calls to
  `org.freedesktop.UDisks2`: `NVMe.Controller` (`GetAll`,
  `SmartGetAttributes`) for NVMe drives and `Drive.Ata` (`GetAll`,
  `SmartGetAttributes`) for SATA drives.
- **SMART (fallback)**: `smartctl -j -a /dev/<disk>`, parsed from its JSON
  output. Permission errors, missing tools and unsupported USB bridges are
  reported as readable reasons rather than failures.
- **Partitions**: sysfs partition entries are matched with `/proc/mounts` and
  `statvfs()` for usage.
- **Benchmark**: the helper creates one preallocated file, runs all read and
  write tests against it with worker threads and synchronous I/O calls
  (`pread`/`pwrite`), writes progress JSON to the run directory every 150 ms
  and writes the final result to the plugin data directory. Progress is read
  by the QML UI through a watched file; cancellation is a `bench.cancel` marker
  file written by the helper's `cancel-benchmark` command.

## Benchmark reference

| Setting | Values | Default |
| --- | --- | --- |
| Test size | 64 / 128 / 256 / 512 / 1024 MiB | 256 MiB |
| Passes | 1 / 3 / 5 | 3 |

- Each test runs read first, then write. Every pass repeats all four tests and
  both directions, so total data moved is larger than the test size.
- Speeds are reported in MiB/s (labelled MB/s, following the CrystalDiskMark
  convention).
- The free-space check requires the test size plus 64 MiB of headroom.
- Benchmarking a slow drive or a large size takes proportionally longer;
  `Cancel` is always available.

## Settings reference

Plugin settings are stored by Serpantinum in the shell configuration under
`plugins["nathant.disk-center"].settings`:

| Key | Meaning |
| --- | --- |
| `bench_size` | Selected test size in MiB (64–1024). |
| `bench_passes` | Number of passes (1–5). |
| `selected_disk` | Last selected drive name, for example `nvme0n1`. |
| `selected_target` | Last selected benchmark target, for example `nvme0n1:/`. |

The selected drive and target fall back to the first available drive and its
first writable target when the saved device is no longer present.

## Data and files

- Plugin data directory: `last_bench.json` — the last successful benchmark
  result (mode `0600`).
- Plugin run directory: `bench.json` (live progress and final state) and
  `bench.cancel` (temporary cancellation marker).
- Benchmark directory: `.diskcenter-bench.tmp` while a run is active, removed
  on finish, error or cancel. Default target for the home filesystem:
  `~/.cache/disk-center-bench/`.
- Read-only system sources: `/sys/block`, `/sys/class/nvme`, `/proc/mounts`,
  `/dev/<disk>` via UDisks2 or smartctl.

## Limitations

- SMART support depends on the drive, controller and USB bridge. Many USB
  flash drives and some USB-SATA bridges do not expose SMART; these show as
  **Unknown**.
- Direct `smartctl` access generally needs root; install and run `udisks2` for
  unprivileged NVMe/ATA health data.
- The benchmark measures a file on the mounted filesystem, not the raw block
  device. Results include filesystem and page-cache effects, especially when
  the fallback buffered path is used. Use larger test sizes and more passes
  for steadier numbers.
- Running the benchmark on a busy system or during thermal throttling changes
  the numbers. The test is read/write I/O and does consume free space equal to
  the chosen test size while it runs.
- Disk Center is read-only for drive health: it does not start SMART
  self-tests, change APM/standby settings, sanitize or update firmware.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| Health is **Unknown** on NVMe/SATA | Install and start `udisks2` (`systemctl status udisks2`), or install `smartmontools`. Press Refresh. |
| "Permission required" card | Enable Run commands (`exec`) for Disk Center in **Settings → Plugins**, or grant it with `serpantinum plugin permissions nathant.disk-center grant exec`. |
| "No writable mounted filesystem found" | Mount a partition of that drive with write access for your user. Unmounted partitions cannot be benchmarked. |
| "The selected directory is not writable" | Check ownership/permissions of the mount point or of `~/.cache` and retry. |
| "Not enough free space" | Choose a smaller test size or free space on the target filesystem. |
| Benchmark numbers are much higher than expected | A filesystem without `O_DIRECT` support fell back to buffered I/O; the result line shows whether direct I/O was used. |

## Development

No build step is required. The helper is a single Python 3 script using only
the standard library:

```bash
python3 -m py_compile helper/diskcenter_helper.py
serpantinum plugin validate .
serpantinum plugin link /path/to/disk-center
```

Helper commands:

```bash
python3 helper/diskcenter_helper.py --data-dir DIR --run-dir DIR --cache-dir DIR disks
python3 helper/diskcenter_helper.py --data-dir DIR --run-dir DIR --cache-dir DIR benchmark \
  --dir /path/to/target --target-id nvme0n1:/ --size-mib 256 --passes 3
python3 helper/diskcenter_helper.py --data-dir DIR --run-dir DIR --cache-dir DIR cancel-benchmark
```

## License and credits

AGPL-3.0-or-later. See [LICENSE](LICENSE).

CrystalDiskInfo and CrystalDiskMark are names of products by Crystal Dew
World; Disk Center is an independent plugin and is not affiliated with them.
