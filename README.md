# Pulse

A live system monitor for Apple silicon Macs: a menu bar item, a draggable desktop widget, and a detailed dashboard.

## What it shows

- **Menu bar:** memory load, chip temperature and battery level.
- **Desktop widget** (small, medium or large, five designs): memory load bar and ring, CPU, chip temperature, battery, power draw, the top apps by memory, CPU, power, network or disk, and a scrollable battery history since the last full charge.
- **Dashboard** (click the widget):
  - **Energy:** per-app power, share, battery per hour, energy used, CPU, memory, network and disk.
  - **CPU:** per-core load, GPU busy %, fans, thermal throttling.
  - **Memory:** breakdown, compression, swap, and a 5-hour history with clickable spikes that show which apps grew.
  - **Battery:** history since 100% with clickable usage peaks, battery use by app, sleep and wake-ups, what's keeping the Mac awake, charger details, time-left estimates and battery temperature.
  - **AI:** your ChatGPT plan's weekly and 5-hour limit % (from Codex), and tokens used by Claude Code and Codex today, this week, per day and per model.

## Build

Needs only the Xcode Command Line Tools (no Xcode project).

```bash
./build.sh
```

This compiles `build/Pulse.app` (app plus widget extension) and signs it ad hoc for local use. To install:

```bash
ditto build/Pulse.app /Applications/Pulse.app && open /Applications/Pulse.app
```

## Layout

- `Sources/Shared` — data model, system readers, widget views and themes (used by the app and the widget).
- `Sources/App` — the menu bar app, samplers, history logs, desktop widget window and dashboard.
- `Sources/Widget` — the WidgetKit extension.
- `Resources` — Info.plists, entitlements and the app icon.
- `tools/make_icon.swift` — generates the app icon.

## Data

History is stored locally in `~/Library/Application Support/Pulse/` (battery log: 3 days, memory log: 1 day). AI usage is read from the logs Claude Code (`~/.claude/projects`) and Codex (`~/.codex/sessions`) already keep. Nothing leaves the Mac.

## License

MIT. See [LICENSE](LICENSE).
