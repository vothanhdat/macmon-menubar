# <img src="docs/icon.png" width="40" align="top" alt=""> MacMon Indicator

A tiny macOS menu bar monitor for Apple Silicon: CPU, GPU, RAM, power, battery, temperature,
fans and disk, with up to 30 days of history and a top-processes list. Sensor data comes from
[macmon](https://github.com/vladkens/macmon) (sudoless). This project is an unofficial frontend for it.

**Website:** [vothanhdat.github.io/macmon-menubar](https://vothanhdat.github.io/macmon-menubar/)

| Menu bar | Warning | Menu |
|---|---|---|
| ![menu bar](docs/menubar-light.png) | ![warning](docs/menubar-warning-light.png) | ![menu](docs/dropdown-dark.png) |

_Screenshots use demo history and demo process names._

## Features

- **Two-line menu bar item** with an icon per value (or one line, icons optional). Pick up to 6 metrics,
  and adjust text size, line spacing, item spacing and opacity. Values turn orange or red past your limits.
- **Menu**: a native macOS menu, so it has the same glass look as your other menu bar menus. It holds
  filled bar charts for 1m / 5m (default) / 1h / 24h / 7d / 30d in one or two columns, with gridlines at
  local clock times (every 10 s, 1 min, 10 min, 4 h, day, 5 days), labeled on the chart under the pointer. You choose which
  charts appear and in what order, and where the values go (in the chart, on the label row, or split).
  The solid bar is the average, the faint bar is the peak, so short spikes stay visible. CPU, GPU,
  RAM and Temp bars blend into red as they near your warning limits, and values past a limit show
  in red. Hover to read values at any moment. **Click a chart** to see it alone at full width with its
  scale; click again to go back. **Zoom in time** with the scroll wheel or a pinch over the charts, or
  drag across a chart to zoom into that stretch: every chart follows, drawn with the finest buckets
  kept for that time (the last hour of 24h at 10 s). Scroll sideways to move along; click the range
  or double-tap with two fingers to see its whole window again. Chart height is adjustable.
- **Top processes**: CPU, CPU time, RAM, disk and kernel time. By default you get the top 2 by each
  column (10 rows); click a column to see the top 10 by that column (click again to go back).
- **Dashboard window**: click the window button next to "Now" in the menu (or **Open in Window**)
  to keep the charts and processes on screen. Resize it and the charts grow and the process list
  shows up to 20 rows. It reopens where you left it, also after login. While it's open the app
  shows in the Dock and ⌘-Tab; close it and the app goes back to the menu bar only.
- **Battery** charge/discharge watts and level, **disk** read/write throughput and **disk operations** per
  second. Many small reads or writes (a big `git status`, an indexer, a package install) can slow
  the whole Mac while the MB/s stay low; the **Disk ops** chart shows them.
- **Two-in-one charts**: **Battery & time** is the battery level with each bar colored by what the
  battery did then (draining, charging, or neither), and the time to empty or to full: macOS's
  estimate now, the app's own on earlier bars and while charging is on hold. **Temp & fans** is
  the temperature with the fans' speed as a line over it, so you see the fans answer the heat.
- **Network** received and sent per second, over Ethernet and Wi-Fi, as a chart and as a menu bar
  value.
- **Storage**: used and free space of the startup disk, as a chart and as menu bar values.
- **Process History** (in the menu): every 5 minutes, in the background, the app adds up what each
  app and program used: running time, launches, average lifetime, copies running at once, CPU time,
  CPU energy and average power, average and peak memory, disk read and written, network received and sent. Programs are kept by
  path, not pid, and an app's helper processes add up under the app (or see each executable). Pick
  Today, 24 hours, 7, 30 or 90 days; click a column to sort. It also shows how much of a battery
  charge each app's CPU work took, points out apps using far more CPU than they usually do (with a
  notification if you want one), and `macmon-indicator --export` gives the numbers as CSV or JSON.
  See [Process history](#process-history).
- **In a terminal, also over SSH**: `macmon-indicator` shows the same charts, top processes and
  process history in a terminal, from the app running on that Mac. See [In a terminal](#in-a-terminal-also-over-ssh).
- **Your other Macs** (optional, through iCloud Drive): each Mac puts a copy of its charts, top
  processes and process history in iCloud Drive, and the menu shows your other Macs above the
  charts, Process History in a menu next to its ranges. Not live, but looking at one asks it for
  the latest: straight from it in a second or two when it's on the same network or tailnet
  (Tailscale), else through iCloud Drive. See [Other Macs](#other-macs-through-icloud-drive).
- **Optional root mode** to see disk use of system processes (Spotlight, Time Machine, …).
- Starts at login, no Dock icon (unless the dashboard window is open), stays out of the way.

## Requirements

Apple Silicon Mac, macOS 13 or newer. That's all for the download: macmon is included in the app.

## Install

### Homebrew

```bash
brew install --cask vothanhdat/tap/macmon-indicator
```

Then open **MacMon Indicator** and turn on **Settings… → Launch at login**. Update with
`brew upgrade --cask macmon-indicator`; remove with `brew uninstall --cask macmon-indicator` (add
`--zap` to also delete history and settings). The cask clears the quarantine flag for you, so there
is no Gatekeeper prompt.

### Download

1. Download `MacMon-Indicator-<version>.zip` from
   [Releases](https://github.com/vothanhdat/macmon-menubar/releases/latest), unzip it, and move
   **MacMon Indicator.app** to `/Applications`.
2. The app isn't notarized (that needs a paid Apple Developer ID), so macOS blocks a downloaded copy
   the first time. Either run this once:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/MacMon Indicator.app"
   ```
   or open the app, then click **Open Anyway** in System Settings → Privacy & Security.
3. Open it, then turn on **Settings… → Launch at login**.

### Build from source

Needs Xcode Command Line Tools (`xcode-select --install`; full Xcode is not needed) and
`brew install macmon`, which gets bundled into the app. The terminal view (`macmon-indicator`) also
needs [Rust](https://rustup.rs); without it the app builds without the terminal view.

```bash
git clone https://github.com/vothanhdat/macmon-menubar.git && cd macmon-menubar
make install
```

This builds the app and copies it to `/Applications`, and links `macmon-indicator` into Homebrew's
`bin` folder (or prints the `ln` command when it can't). Because you build it yourself, macOS does not
show the "unidentified developer" warning. Then open **Settings… → Launch at login**.

Other commands: `make app` (build only, into `build/`), `make run`, `make uninstall`, `make clean`,
`make dist` (the release zip, in `dist/`).

## Using it

- **Click** (left or right): the menu with charts, top processes, **Open in Window**, **Process History**, **About**, **Settings… (⌘,)** and **Quit (⌘Q)**. About shows the version and the macmon version in use.
- **Settings**: menu bar slots, icons, one or two lines, text size, spacing, edge padding and opacity
  (the menu bar updates live while you drag), menu charts (which, order, columns, value position, height), update interval (on power / on battery), warning limits, launch at
  login, free memory while the display sleeps, root mode, process history (on or off, clear, notify about unusual CPU use), CSV export.

## In a terminal (also over SSH)

`macmon-indicator` shows the menu's charts, top processes and process history in a terminal. It
gets them from MacMon Indicator running on the same Mac, so the numbers match the menu. From another
machine, SSH in and run it:

```bash
ssh mac-mini
macmon-indicator
```

- **Live view**: the charts you chose in Settings over 1m to 30d (`1`–`6` or `←` `→`), and the top
  processes (`s` / `S` cycles the sort column, as clicking a column header does in the menu). Each
  chart is a box with its title, details and value in the top border, in the number of columns set
  in Settings (more when the terminal is too short for them). The bars are braille dots, as btop draws its graphs: two time
  buckets per character, four dots high per row. The average is in the chart's color, the peak in
  muted dots above it. On CPU, GPU, RAM and Temp the color follows the height, shading into red
  toward your warning limit. The charts grow taller in a taller terminal. `h` (or Tab) switches to
  process history, `q` quits.
- **Process history**: `1`–`5` or `←` `→` for the range, `e` apps or executables, `s` / `S` sort
  column, `r` reverse, `/` filter (as you type; Enter keeps it, Esc clears it), `↑` `↓` PgUp PgDn to
  move (the selected program's path shows at the bottom), Esc back. Over the table, in a terminal
  of 26 rows or more, is the window's chart in block characters: the top programs stacked per hour
  or day. Enter charts the row's program (marked `▸`; Enter again or Esc for all programs), `w`
  switches it between alone and with the rest, `c` / `C` the measure (CPU, energy, memory, disk),
  `[` `]` move to a column and show its numbers (Esc leaves), `v` hides the chart. A cell shows two
  parts of a stack exactly; a third one ending in the same cell isn't seen. A program alone has
  its second measure (children's CPU time, peak memory, bytes read) in the column's numbers only.
  Without colors the columns show their height, not their parts. Too narrow for all 90 days: the
  newest that fit.
- **Once**: `macmon-indicator --once` prints the readings and top processes and exits (also when the
  output isn't a terminal). Add `--history` for process history, `--range 1h` (or `today`, `7d`, …)
  for the range, or use `--json` for the app's full reply, for scripts. `--help` lists everything.
- **Export**: `macmon-indicator --export` prints process history as numbers, for a spreadsheet or
  a script: a CSV line per program per hour (`--range today`, the default, or `24h`) or per day
  (`7d`, `30d`, `90d`), with seconds, joules and bytes as they are stored. Add `--json` for a JSON
  array instead. `kind` says what a row is: an `app` (all of its executables together), an
  `executable` (those inside an app are in the app's row too, so don't add the two up), or
  `unseen`. Network bytes are `net_in_bytes` and `net_out_bytes`. What isn't known (energy and disk of system processes without root mode) is empty in
  CSV and `null` in JSON. For example, the CPU energy per app over a week:
  `macmon-indicator --export --range 7d --json | jq 'map(select(.kind == "app")) | group_by(.name) | map({name: .[0].name, wh: (map(.energy_j // 0) | add / 3600)}) | sort_by(-.wh) | .[:10]'`
- **Without logging in to a shell**: a command run by `ssh` doesn't load your shell profile, so
  Homebrew's folder isn't on its PATH. Give the full path:
  `ssh mac-mini /opt/homebrew/bin/macmon-indicator --once`, or `ssh -t mac-mini /opt/homebrew/bin/macmon-indicator`
  for the live view.
- **Colors**: 24-bit where the terminal says it has them (`COLORTERM=truecolor`, which SSH usually
  doesn't pass on), otherwise the 256-color palette, which every terminal has. `NO_COLOR=1` turns them off.

The app must be running on that Mac, so someone must be logged in to its desktop (the app starts at
login). When it isn't running, `macmon-indicator` says so and retries every second; while you're
logged in to the desktop, `open -a "MacMon Indicator"` starts it over SSH. While a terminal is
connected, the app samples every second and scans processes, as it does while the menu is open (see
[Resource use](#resource-use)), also when the Mac's display sleeps. The two talk over a Unix socket,
`~/Library/Application Support/MacMonIndicator/terminal.sock`, that only your user can open. The
terminal view is a small Rust program ([ratatui](https://ratatui.rs)) inside the app,
`Contents/MacOS/macmon-indicator`; the Homebrew cask and `make install` put it on your PATH. With a
downloaded copy, link it yourself:
`ln -s "/Applications/MacMon Indicator.app/Contents/MacOS/macmon-indicator" /opt/homebrew/bin/`.

## Other Macs (through iCloud Drive)

Turn on **Settings → Other Macs → Share with my other Macs through iCloud Drive** on each of your
Macs. A row of names then shows above the menu's charts, and in the window: **This Mac**, then the
others. Click one to see its charts and top processes from its last copy. Its charts end now, like
this Mac's, with the time since that copy hatched grey (`not synced yet`). The range row says when
that copy was made and how old it is (`10:15 · 40 min ago`), and hovering shows that Mac's times.
**Process History** has the same Macs in a menu left of its ranges: pick one for its process
history, from its last copy; the line under the table says when that copy was made.

- **Not live.** Each Mac publishes a copy every hour, before it sleeps and when the app quits. When
  you look at a Mac whose copy is older than 5 minutes (and that can't be reached directly, below),
  your Mac asks it for the latest: the range row says `updating…` until it arrives, usually within
  a minute or two, since the request and the answer both go through iCloud. A Mac that's asleep,
  off or offline answers once it's back; after 5 minutes the row says `no reply`. Click its name
  again to ask again (at most every 5 minutes).
- **On the same network or tailnet it's quicker.** With **Also directly, on the same network or
  over Tailscale** on (it is unless you turn it off), each Mac also offers its copies on the
  network (Bonjour, `_macmon-share._tcp`). Looking at a Mac that's there gets its latest charts
  and processes, or its process history, straight from it, usually in a second or two. Its charts
  then stay live, as this Mac's do: while they're on screen (the menu open, or the window in
  view), it's asked every second for its new readings, and it reads every second meanwhile, as
  when someone looks at it. A Mac that doesn't answer within 15 seconds is asked through iCloud
  Drive instead. What comes over the network stays in memory;
  nothing extra goes to iCloud Drive. Settings lists a Mac as `on this network` or `over Tailscale`.
  - **Tailscale**: Bonjour doesn't cross Tailscale (it's multicast, which Tailscale doesn't
    carry), so each Mac also puts its Tailscale addresses and its port in its copy
    (`networkHosts` and `networkPort` in `info.json`). A Mac that Bonjour doesn't find is tried
    there, as long as this Mac is on Tailscale too. Both Macs need Tailscale on and the same
    tailnet; the app finds Tailscale's addresses itself, nothing to set up. The port stays the
    same from one launch to the next when it can; a new port or a new Tailscale address goes out
    with the next copy, published right away.
  - Only your Macs can connect: each Mac makes a random key and puts it in its copy in iCloud Drive
    (`networkKey` in `info.json`), and the others use it for an encrypted TLS connection (a
    pre-shared key, and a new key for each connection). Other devices on the network only see that
    a Mac offers the service, under its ID. Connections are only taken from the networks the Mac is
    on, and from Tailscale while it's on Tailscale. So a Mac has to share through iCloud Drive to
    be found on the network, and after turning this on its key reaches your other Macs with its
    next copy (published right away when it's on).
  - macOS asks once for Local Network access (System Settings → Privacy & Security → Local
    Network). Without it, your Macs use iCloud Drive only. Turning sharing off makes a new key next
    time, so Macs that had the old one can no longer connect.
- **What's shared**: the Mac's name, model and app version, its history (a copy of `history.bin`,
  about 270 KB), its latest readings and its top 20 processes by each column. About 270 KB per
  copy, so roughly 7 MB a day for a Mac that's on all day.
- **Process history** (on Macs that keep it) goes along as a compressed copy of
  `process-history.sqlite`: the last 24 hours by hour and up to 90 days by day, about 1 MB after
  two weeks and a few MB once it holds 90 days. Being bigger, it isn't in every hourly copy: it goes
  every 6 hours, before the Mac sleeps, when the app quits and whenever another Mac asks for the
  latest. Picking a Mac in Process History asks when its copy is older than 5 minutes. A Mac's
  ranges end at its last scan, so **Today** is that Mac's last day with data. Turning process
  history off on a Mac removes its copy with the next update.
- **Where**: `iCloud Drive/MacMon Indicator/`, one folder per Mac (`info.json`, `history.bin`,
  `process-history.sqlite.lzfse`, `requests.json`). Each Mac writes only in its own
  folder, so iCloud never has two versions of a file to choose between. A Mac's request for the
  latest is a small file in its own folder that the other Mac watches for.
- **Your settings apply**: which charts show, their order and the warning limits are this Mac's.
- **Turning it off** removes this Mac's copy. To remove a Mac you no longer use, pick it next to
  **Forget…** in Settings; a Mac that still shares shows again after its next copy.
- iCloud Drive must be on (System Settings → your name → iCloud → iCloud Drive). Your live data,
  history and settings stay where they are; only the copies go to iCloud Drive.

## Resource use

Measured on a MacBook Pro M4 Pro, on battery, 5 s interval, menu closed:

| Process | CPU (% of one core) | Memory (footprint) |
|---|---|---|
| MacMon Indicator | 0.2–0.4% | 11 MB (about 20 MB once the menu has been opened) |
| macmon | 0.30% | 11 MB |
| nettop and script (only with process history on) | 0.2% | 4 MB |
| **Total** | **~0.7–0.9%** | **~26–35 MB** |

At the default 2 s interval on power, expect roughly twice the CPU. While the menu is open, or the
dashboard window can be seen, it samples every second and scans processes every 2 s: about 2% of
one core for the app, plus about 1.6% for the `/bin/ps` run it uses to read system processes (about
30 ms of CPU each time; root mode does without it). A minimized, covered or hidden window costs nothing: updates pause until it shows again.
A bigger window doesn't draw slower (about 1 ms per update at any size); it needs a few MB more for
its picture. While you drag its edge it lays out and redraws only when you pause or let go. macOS also uses up to ~170 MB of graphics memory
for the menu's glass window and frees it 20 to 40 s after the menu closes. The first time the menu is
drawn, macOS sets up the menu machinery (the glass effect, layout, fonts), which adds a few MB that
stay. It doesn't grow on later opens, and all of the app's own menu objects are freed on close.

**Footprint vs RSS.** Activity Monitor's *Memory* column (and the app's own process list) shows the
footprint: memory that belongs to this app alone. `htop` and `ps` show RSS, which also counts pages of
shared system frameworks and files the app has touched; those pages are shared with every other app.
RSS is about 73 MB at launch and about 100 MB after the menu has been shown. It doesn't go down
when the menu closes, because those pages stay mapped until macOS needs the memory back. Only a new
process gives them back, so the app restarts itself quietly while the displays sleep (see below).

How it stays small:

- **No sensor code in the app.** macmon does the sampling. The app reads one JSON line per interval
  and decodes only the ~15 fields it uses (about 2 ms of work per sample).
- **AppKit only, no SwiftUI.** Charts are drawn by hand with Core Graphics.
- **Cheap hovering.** Moving the pointer over the charts never redraws the bars. The cursor is a
  layer that only moves, and each value is a small layer redrawn only when its text changes (at most
  30 times a second). Redrawing even part of a view on every move costs AppKit several ms, so a fast
  sweep across the charts went from about 27% of one core to about 8%.
- **Few menu bar redraws.** Each change of a menu bar item costs macOS about 20 ms of CPU, more than
  everything else the app does. The item is a pre-rendered image (a template image, so macOS tints it
  itself) that is replaced only when the text or color changes. **Ignore small changes** (on by
  default) keeps a number until it moves by a noticeable step or is a minute old. Warnings always
  show immediately, and the menu always shows exact values. This cut the app's CPU from 0.42% to 0.18%.
- **Adaptive interval:** 1 s while the menu is open, the window can be seen or a terminal view is connected, your setting on power or battery,
  10 s while the displays sleep, stopped during system sleep. Changes are debounced: sweeping the
  mouse along the menu bar opens and closes menus, and that doesn't restart macmon.
- **Process scanning runs only while the menu is open, the window can be seen or a terminal view is connected.**
- **Space-efficient malloc.** The app's Info.plist sets `MallocSpaceEfficient=1`, so freed memory
  goes back to macOS instead of staying cached in the app: about 3 MB less at launch and up to 18 MB
  less after the menu has been shown.
- **Quiet restart.** When the menu has made the app at least 12 MB bigger (RSS) and the displays
  have been asleep for a minute, the app saves its history, launches a fresh copy of itself and
  quits. Nobody sees the menu bar item go and come back, and memory returns to launch level
  (about 11 MB footprint, 75 MB RSS). Turn it off with **Settings → Free memory while the display sleeps**.
- **History is one fixed-size memory-mapped file** (~285 KB, never grows). Writing a sample is just a
  memory write, and the file is flushed once a minute.

## How it works

```
macmon pipe -i <ms> ──JSON lines──▶ MacMonIndicator.app
                                     ├─ + disk throughput and operations, disk space, battery watts and time left (no root)
                                     ├─ status item (two-line grid)
                                     ├─ history: 6 round-robin tiers in history.bin
                                     │    1m @1s · 5m @5s · 1h @10s · 24h @4min · 7d @30min · 30d @2h  (avg + max)
                                     ├─ menu (NSMenu; built on open, freed on close)
                                     │    └─ process monitor: libproc (your processes) + /bin/ps (others)
                                     │                        or the root helper (everything)
                                     └─ terminal.sock (JSON lines) ◀── macmon-indicator in a terminal
                                                                       (Terminal/, Rust + ratatui)
```

History lives in `~/Library/Application Support/MacMonIndicator/history.bin`, process history in
`process-history.sqlite` next to it. Time when the Mac was
asleep or the app wasn't running shows as a gap. Export it from Settings as CSV. The file records its
own layout, so when a new version adds a range, the existing ranges are kept.

## Process history

Every 5 minutes the app reads each process's running totals (CPU time, CPU energy, disk bytes) and
adds what changed since the last scan to its program's hour. Because the totals keep counting
between scans, a process that is running at two scans is counted exactly, however short its bursts.
What 5-minute scans miss:

- processes that start and end between two scans (a quick `git`, a compiler run), and
- what a process used between the last scan and its end.

That CPU time shows under the table as **Unseen**: the whole Mac's CPU time minus what the scans
found. Without root mode it also includes the kernel's own work, which `/bin/ps` doesn't list. Peak
memory of a single copy is exact (macOS records it); average memory, copies at once and lifetimes
come from the scans.

- **Programs** are kept by executable path. Homebrew's version folder is left out, so `node` keeps
  its history across upgrades. Interpreters count as one program: every Python script is `python3`.
  **Apps** add up all executables inside the `.app` (Chrome and its helpers); **Executables** shows
  each one.
- **Energy** is CPU energy as macOS counts it per process (GPU work isn't included). **Power** is
  energy ÷ running time.
- **Battery** (on Macs that have one) is the CPU energy a program used while the Mac ran on its
  battery, as a share of a full charge: 12% means it used about an eighth of a charge. It is
  counted only since 0.1.10 (older history shows 0%), by the power source at each scan, and like Energy it
  is CPU energy only: the display, the GPU and the rest of the Mac are not in it. A full charge is
  the battery's capacity now (its mAh at 3.8 V per cell).
- **Unusual today**, under the table, lists apps whose CPU time today is far more than they
  usually use: at least 10 minutes, 3 times their average day and 1.5 times their busiest day, of
  the days they ran in the 14 before today (at least 3). Turn on **Notify when an app uses far
  more CPU than usual** in Settings for a notification, once per app per day; clicking it opens
  Process History. It's checked at each scan with two small queries, and off by default (macOS
  asks whether the app may show notifications when you turn it on).
- **Children** is the CPU time of the processes a program started that have ended, with theirs, as
  macOS counts it for the parent once it has collected them (`ri_child_*`). It catches the quick
  `git` and compiler runs the scans miss, under whatever started them (your shell, `make`). A child
  a scan did see also counts under its own name, so don't add Children to CPU time. Children still
  running, and ones the parent never waited for, aren't in it.
- **Received** and **Sent** are the bytes a program moved over Wi-Fi and Ethernet, for every
  process, also without root mode. macOS has no call an app may use for this, so the app runs
  the system's `nettop` in the background while process history is on and reads it every 5
  seconds (through `/usr/bin/script`, which gives it the terminal it needs and ends it when the
  app ends). Loopback is left out, and traffic through a VPN counts for the VPN's process, not
  for the app that sent it. What a process moves between its last reading and its end is missed.
  A program that only ran between two scans can still have bytes here, with no running time.
  Counted only since 0.1.10; older history shows 0.
- **Chart** under the table, a column per hour (Today, 24 Hours) or per day, of CPU time, CPU
  energy, memory, disk bytes written or network bytes (received plus sent). With no row selected it stacks the programs with the most
  of that (up to 8, each at least 1% of the total; their colours are next to their names in the
  table), the rest as **Other**, and for CPU what no scan could place as **Unseen**. Select a row
  for that program **Alone** (with its children's CPU time, peak memory, bytes read or bytes sent as a line) or
  **With the rest** (its part of everything). Click the row again, or press Esc, for all programs.
  Point at a column for its numbers. Stacked memory is averaged over the whole hour or day, so the
  parts add up; a program alone shows its average while it was running.
- **System processes** show CPU time and memory only, unless root mode is on (then also energy,
  disk and children). A root helper installed by an older version doesn't report these: turn root mode off and on.
- **Kept** hourly for 48 hours and daily for 90 days, in an SQLite file of a few MB. It's written once
  an hour and when the Mac sleeps or the app quits. A scan costs about 1 ms for your processes plus
  about 25 ms for `/bin/ps`. Turn it off or clear it in Settings.

## Root mode (optional, off by default)

Without root, macOS only lets an app read disk I/O for **your own** processes. System processes
show CPU and RAM (from `/bin/ps`), and their disk use is grouped as "System processes" under the list.

Turning on **Settings → Show system processes** asks for your admin password and installs a small
helper ([`Helper/helper.c`](Helper/helper.c), ~150 lines):

- `/Library/PrivilegedHelperTools/local.MacMonIndicator.helper` + a LaunchDaemon plist
- **Started on demand** by launchd when the menu (or a process history scan) asks for data. It
  **exits after 30 s** idle.
- **Read-only.** It answers exactly one request (`snapshot`) with per-process CPU time (and the
  kernel's part of it), memory, disk bytes, start time, CPU energy, peak memory, its children's CPU time and path. It accepts
  no other commands, writes no files, and only answers your user id.
- **After an update,** a helper installed by an older version keeps working but may report less
  (kernel time for the process list; energy, disk, paths and children's CPU time for Process History); the window that
  misses them says so. Turn the setting off and on to install the new one.

Turning it off removes it (asks for the password again). Manual removal:

```bash
sudo launchctl bootout system/local.MacMonIndicator.helper
sudo rm -f /Library/LaunchDaemons/local.MacMonIndicator.helper.plist /Library/PrivilegedHelperTools/local.MacMonIndicator.helper
```

## Notes on the numbers

- **CPU %** in the menu bar is the share of all cores that are busy (like Activity Monitor's total).
  In the process list it's % of **one** core, so a busy process can show more than 100%.
- **CPU time** in the process list is the total CPU a process has used since it started, as in
  Activity Monitor. Sort by it to find what has been busy all along, not just right now.
- **Kernel** in the process list is the part of a process's CPU spent in the kernel on its behalf:
  system calls (opening, reading, listing files), page faults, talking to hardware. macOS doesn't
  count disk operations per process, and this is the closest sign of heavy file work: a process
  walking or checking many small files spends most of its CPU here (a test job: 86% of a core),
  even when the files come from memory and the drive never sees them. Busy apps at rest stay around
  1-3%; WindowServer is often higher because drawing goes through the kernel. Time spent waiting
  (for a slow disk, say) isn't CPU time and doesn't count.
- **GPU %** is frequency-weighted, as macmon reports it.
- **Temperatures** are macmon's CPU/GPU averages. **Power** "System" is the whole machine.
- **Battery** is + when charging and − when discharging. **Battery level** charts the charge
  over time (0–100%), with the watts beside it.
- **Battery & time** charts the same level. Its bars are orange while the battery drained, green
  while it charged, and grey when it did neither (full, or charging on hold, as Optimized Battery
  Charging does at 80%). Beside it is the time macOS's battery menu and `pmset -g batt` show:
  "3h 05m left", "48m to full" or "full". Where macOS has none, the app works out its own, marked
  with a "~": while charging is on hold, how long the battery would last if you unplugged now
  ("~7h 30m if unplugged"), and in the minute macOS is still calculating after you plug in or out.
  Hovering an earlier bar shows the app's estimate for then ("~2h 10m left", "~45m to full"). It is
  the energy left, or still to add (the level × the battery's capacity in Wh, from its full-charge
  mAh), over the watts averaged over 2 minutes, or over the bar where a bar is longer: the Mac's
  own watts while draining or on hold (on battery they match the drain within a few percent, and
  they don't flip when you plug in or out), the battery's while charging. It takes the watts as
  they are, so near full, where charging slows, its "to full" comes out early. Other Macs send
  their capacity too; one running an older version shows no time on its earlier bars. Where the
  label row is too short, the watts go first, then the words after the time ("~7h 30m").
- **Temp & fans** is the Temp chart with the fans' speed as a blue line, from 0 to their top speed
  (labelled at the top right); with two fans it follows the faster one. Fans that are off run
  along the bottom. On a Mac without fans it is the Temp chart. The terminal view shows these two
  charts' bars, without the colors by battery state and without the fan line.
- **Disk** totals include every block device (internal and external). **Disk ops** counts the
  read and write operations the drives carry out; idle is usually well under 1000 per second. The
  process list can't show operations per process: macOS only reports bytes per process.
  Small files that are already in memory never reach the drive, so they don't count here; reading
  them shows up as CPU time instead.
- **Network** counts Ethernet and Wi-Fi, received on top and sent below. Loopback and tunnels are
  left out, so VPN traffic is counted once, on the interface that carries it. The numbers come
  from macmon 0.12 or later (the bundled one is); with an older macmon the chart stays empty.
- **Storage** is the startup disk, in GB of 10⁹ bytes as in Finder, read every 30 seconds. Free is
  what Finder calls available: it includes purgeable space (local Time Machine snapshots, caches),
  which macOS clears by itself when something needs it, so it can be well above what `df` shows.
  Another Mac running an older version shows no data here.
- **Chart scales**: CPU, GPU, Battery level and Battery & time use 0–100%, Temp and Temp & fans 0–100°, RAM and
  Storage 0 to total, and Fans and the fan line 0 to the fans' top speed. Power, Battery, Disk, Disk ops and Network go from 0 to a round number above the highest
  value in view (Disk ops at least 1000, Network at least 100 KB/s); the disk and network charts
  use one scale for their top and bottom halves, so equal heights mean equal amounts. Small labels in the chart's corners show the scale
  of Power, Battery, Disk, Disk ops, Network, Fans and the fan line. Turn on **Settings → Zoom Temp, RAM
  and Storage** to scale those (Temp & fans too) to the range their data covers; their labels then show the highest and lowest
  values in view. A dashed red line marks your warning limit whenever it falls inside the visible
  range.
- **Warning colors** in the charts follow the value, not the bar's height, so they mean the same on
  any scale. Bars blend from the chart's own color into red over the last quarter of the scale
  below your limit (25 points for CPU, GPU and Temp, a quarter of total RAM), and are fully red at
  the limit and above. Temp is orange so that its red stands out.

## Troubleshooting

- **Values show "–"**: macmon isn't running. The menu shows a line explaining why. The app uses its
  bundled macmon (`Contents/MacOS/macmon`) when it has one, otherwise one from Homebrew
  (`brew install macmon`). To use another copy: `defaults write local.MacMonIndicator macmonPath /path/to/macmon`.
- **Log**: `/usr/bin/log show --last 1h --predicate 'subsystem == "local.MacMonIndicator"'`
  (macmon starts and exits, sleep and wake).
- **Reset history**: quit the app and delete `~/Library/Application Support/MacMonIndicator/history.bin`.

## Development

```bash
make test                                                         # unit tests (swift test, cargo test)
make app                                                          # build into build/
"build/MacMon Indicator.app/Contents/MacOS/MacMonIndicator" --snapshot out --demo   # render UI to PNGs
"build/MacMon Indicator.app/Contents/MacOS/MacMonIndicator" --bar-previews looks.png # menu bar look sheet
"build/MacMon Indicator.app/Contents/MacOS/MacMonIndicator" --about out             # About panel, light + dark
"build/MacMon Indicator.app/Contents/MacOS/MacMonIndicator" --iconset i.iconset     # app icon PNGs (make app builds AppIcon.icns from them)
"build/MacMon Indicator.app/Contents/MacOS/MacMonIndicator" --layout-previews l.png  # chart layout sheet
./build/macmon-indicator-helper --stdout | head                   # helper output (your processes)
```

The tests in `Tests/` cover sharing with other Macs (the shared folder, requests and their
answers, reading a copy of another Mac's history and process history; on the local network, the
messages, which addresses connections are taken from, Tailscale's addresses, keeping the port, and
a real encrypted connection on this Mac, with the right key and a wrong one), the history file (buckets, gaps, restart, reading a file from an older
version), how process scans are added up and kept by hour and day, and the process history
database. They use Swift Testing, which the Command Line Tools include, write only to temporary
folders, and take their times as arguments, so days of scans run in a moment. GitHub Actions runs
`make test` and `make app` on every push and pull request (`.github/workflows/test.yml`).

To measure memory the same way each time, run the binary with `MACMON_DEBUG_MENU_CYCLES=3`
(and `MallocSpaceEfficient=1`, which `open` would set from the Info.plist). The app opens and closes
its menu three times and prints footprint and RSS at fixed times after each close.
`MACMON_DEBUG_MENU_HOLD` (seconds open, default 6) and `MACMON_DEBUG_MENU_GAP` (seconds between opens,
default 60) adjust the timing. Add `MACMON_DEBUG_FAKE_DISPLAY_SLEEP=1` (and `MACMON_DEBUG_RESTART_DELAY=5`)
to test the quiet restart: after the last cycle the app acts as if the displays went to sleep.

`MACMON_DEBUG_HOVER=1` (with a hold of about 20 s) measures CPU while the menu is open: with the
pointer still, while sweeping the charts, and while sweeping a zoomed chart (synthetic mouse events at
120 Hz). `MACMON_DEBUG_PANEL=1` shows the charts in a floating panel at the bottom right instead of
the menu, because an open menu takes the keyboard and typing elsewhere closes it.
`MACMON_DEBUG_WINDOW=1` uses the dashboard window instead (it doesn't take focus): the same tests with
clicks sent through the window, then three window sizes, then minimize and restore.
`MACMON_INDICATOR_HISTORY_DIR=<dir>` keeps a test build away from your real history.
`MACMON_INDICATOR_SHARE_DIR=<dir>` shares through that folder instead of iCloud Drive, and
`MACMON_DEBUG_MAC_ID` and `MACMON_DEBUG_MAC_NAME` give a copy of the app another identity: two
copies with their own history folders, IDs and the same share folder act as two Macs, and find each
other on the local network too (`dns-sd -B _macmon-share._tcp` lists them). With
`MACMON_DEBUG_NO_BONJOUR=1` a copy doesn't look with Bonjour, so it reaches the other one through its
Tailscale address (with Tailscale on).
`MACMON_DEBUG_RENDER=<dir>` also saves screen captures of the charts during the test.
`--settings <dir>` renders the Settings window, light and dark.
`--process-history <dir>` runs the process tracker on a throwaway file with 3 s scans (restarting it
once, as a quit and relaunch would), prints the top programs and renders the Process History window.
`MACMON_DEBUG_PROCESS_INTERVAL=<seconds>` shortens the scan interval in a test build.

The terminal view finds a test build the same way: run both with the same
`MACMON_INDICATOR_HISTORY_DIR`, e.g. `MACMON_INDICATOR_HISTORY_DIR=/tmp/mmi cargo run --manifest-path Terminal/Cargo.toml`.
(When that folder's path is too long for a socket address, over about 100 characters, both use the
per-user temporary folder instead.) Its messages are in `Terminal/src/proto.rs` and
`Sources/MacMonIndicator/TerminalServer.swift`; change them together and bump `version` in both
when an older terminal view couldn't read the new replies. `Tests/protocol/` holds a reply and a
request of each kind, and both sides are tested against those files, so a field changed on one side
only fails `make test`. After changing a reply on purpose, write the files again with
`MMI_UPDATE_FIXTURES=1 swift test`, then make the Rust side read them.

The website is `docs/index.html`, one file with no build step, served by GitHub Pages from the
`docs/` folder on `master`. To look at it locally: `python3 -m http.server --directory docs`.

**Releasing a new version:**
1. Set `VERSION` in the Makefile, and `version` in `Terminal/Cargo.toml`.
2. Run `make dist`.
3. Publish the zip as a GitHub Release tagged `v<version>`.
4. In [vothanhdat/homebrew-tap](https://github.com/vothanhdat/homebrew-tap), update `version` and
   `sha256` in `Casks/macmon-indicator.rb` (`make dist` prints the checksum). The cask puts the
   terminal view on the PATH with
   `binary "#{appdir}/MacMon Indicator.app/Contents/MacOS/macmon-indicator"`.

## License

MIT. The app bundles [macmon](https://github.com/vladkens/macmon) (MIT, © vladkens; its license is in
`Contents/Resources/macmon-LICENSE`) and runs it as a separate program.
