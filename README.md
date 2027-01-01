<div align="center">

<img src="src/app.png" width="96" alt="BoostDeck icon">

# BoostDeck

**Preview-first Windows cleanup, one-click RAM and GPU memory boost, and per-game optimization for Steam and Epic.**
Every change is shown before it is applied. Settings are backed up and can be undone; deleted files, uninstalled
apps and compression can't.

[![Release](https://img.shields.io/github/v/release/eneuafordevelopers/BoostDeck)](https://github.com/eneuafordevelopers/BoostDeck/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4)
[![Stars](https://img.shields.io/github/stars/eneuafordevelopers/BoostDeck?style=social)](https://github.com/eneuafordevelopers/BoostDeck/stargazers)

English · Türkçe · 简体中文 · Русский · Español · Português (Brasil) — light / dark / follows Windows

⭐ **If BoostDeck helps you, please star the repository.** It is the easiest way to help the project grow.

</div>

![Home](docs/home.png)

## Download

1. Download **`BoostDeck-v<version>.exe`** from [Releases](https://github.com/eneuafordevelopers/BoostDeck/releases/latest):
   one file, nothing else to unzip or install first.
2. Double-click it and accept the administrator prompt. Setup asks for your language, installs to
   `C:\Program Files\BoostDeck` and can start the app. Without the prompt it installs for your user only and opens in
   preview mode.
3. Read and accept the terms of use on the first start ([English](terms/en.md), [Türkçe](terms/tr.md)). You can change
   the language later in Settings.

### Updates

BoostDeck asks GitHub once a day whether there is a newer version. It downloads a new one in the background, compares it
with the SHA-256 GitHub lists for the release and installs it when BoostDeck quits, or when it starts with Windows. Your
settings and backups stay, and if a file cannot be replaced the old version is put back. If Windows would have to ask for
permission, or you turned automatic updates off in **Settings → Automation**, a card offers an **Update** button instead.

Version 1.0 has no updater: download the new exe once, run it and press **Update**.

BoostDeck runs on **Windows 10 and 11** only. On older Windows, Windows Server or Wine, setup stops with a message
before it writes anything.

### Uninstall

**Settings → Apps → Installed apps → BoostDeck → Uninstall.** BoostDeck asks first whether to undo the changes
it made to Windows:

* **Undo Changes and Remove:** every setting BoostDeck changed is undone, then BoostDeck and its data are removed.
* **Keep Changes and Remove:** BoostDeck is removed, but the changes and their backup stay; installing it again lets you undo them later.

Scheduled cleanup, start with Windows and the Start menu entry are removed in both cases. For scripts:
`uninstall.exe --uninstall --quiet` (add `--revert` to undo the changes too).

<img src="docs/welcome.png" width="520" alt="Language choice">

The exe is not code-signed yet, so Windows SmartScreen may show "Windows protected your PC". Choose
**More info → Run anyway** only after the file's SHA-256 matches the one in the release notes
(`Get-FileHash .\BoostDeck-v<version>.exe`), or build the exe yourself from the source (see [Build](#build)).

## Home

| | What it does |
|---|---|
| **Free Up RAM** | Closes the background apps you tick (safe helpers are pre-ticked, apps with a window are never touched), trims working sets and, as administrator, purges the standby list. The app in front (your game) is never trimmed. |
| **Free GPU Memory** | Restarts the graphics driver (Win + Ctrl + Shift + B). The screen blinks once, apps keep running. |
| **Cleanup** | Checklist with sizes: temp files, browser and launcher caches, update leftovers, crash dumps, old logs, Recycle Bin, broken shortcuts, empty folders, invalid registry entries (backed up), thumbnail and shader caches. Open apps are skipped. |
| **Deep Clean** | Large apps with an Uninstall button, old Windows updates (DISM), reserved storage, hibernation file, CompactOS, **game compression**, **likely duplicates** moved to the Recycle Bin, and your largest files. |

## Games

BoostDeck finds your Steam and Epic games. For each one it offers three tweaks, applied with one **Optimize**
button and undone with that game's **Undo**:

* fullscreen optimizations off,
* high CPU priority (never for games with anti-cheat),
* the dedicated GPU on laptops with two graphics cards.

**Boost & Play** frees RAM and then starts the game through its store. Optionally, BoostDeck boosts automatically
whenever a game starts, even from the tray. Games with a profile also get the right exe and in-game setting tips.

![Gaming](docs/gaming.png)

**Profiles today:** Counter-Strike 2, Dota 2, PUBG: Battlegrounds, Apex Legends, Grand Theft Auto V (Legacy and
Enhanced), Fortnite, Forza Horizon 4, Resident Evil 4, Car Mechanic Simulator 2018.

### Adding a game

Game support grows one file at a time; pull requests are welcome. Copy `games/_template.json` to
`games/<game-id>.json`:

| Field | Meaning |
|---|---|
| `id` | short unique id, also used for per-game undo |
| `name` | display name |
| `steam` | Steam app id (from the store URL), or a list of ids for several editions |
| `epic` | Epic `AppName` from the launcher manifest (instead of `steam`) |
| `exe` | path(s) of the game exe inside the install folder; the first one found is used |
| `antiCheat` | `true` for games with anti-cheat |
| `tweaks` | any of `fso`, `priority`, `gpu`; leave out `priority` when `antiCheat` is `true` |
| `tips` | short in-game tips as `{ "en": "…", "tr": "…" }`; missing languages fall back to English |

## Other pages

| Page | Settings (each one previewed and switched on by you; undoable, except removing apps) |
|---|---|
| Performance | Startup launchers off, best-performance power mode, vendor services on demand, telemetry, background Store apps, "End task" in the taskbar, Hyper-V / WSL off |
| Gaming › All games | Game DVR off, Xbox Game Bar removal (and its `ms-gamingoverlay` popup), Game Mode + hardware GPU scheduling, games on the dedicated GPU, mouse acceleration, network throttling |
| Graphics | Settings the NVIDIA / AMD apps don't expose: GPU priority for games, windowed-game optimizations + VRR, driver timeout (TDR), MSI interrupt mode, multi-plane overlay off, NVIDIA telemetry, AMD ULPS |
| Declutter | Preinstalled apps (Candy Crush, Clipchamp, News…), ads and suggestions, web results in Start, Widgets, Recall, Copilot |
| System Report | Read-only: unexpected shutdowns, blue screens, WHEA, disk errors, driver resets, Explorer crashes, old GPU drivers, low disk, single-channel RAM |
| Settings | Theme, language, start with Windows (tray), automatic RAM boost above 85 %, weekly cleanup on the day and time you pick, undo |

![Graphics](docs/gpu.png)

BoostDeck deliberately does **not** turn off Defender, the firewall or memory integrity, touch your Downloads,
clear Prefetch or disable updates. Those cause more harm than good.

## Find Files

Type part of a name and the matching files and folders on all fixed drives appear at once (Ctrl+F from any page). Enter or a
double-click opens the file, the folder button shows it in Explorer. `*.mp4`, `report.t?t` and `folder\name` work, and
`istanbul` also finds `İstanbul`. The page only reads names; the list stays in memory and is dropped after use.

## Safety

* **Scanning never changes anything.** Detection is read-only and works without admin rights.
* A **System Restore point** is created before settings are applied.
* The **original value** of every setting is saved to `%ProgramData%\BoostDeck\backup.json` before it is changed;
  if it cannot be saved, the setting is not touched. **Settings → Undo Changes** restores every
  saved setting, and each game has its own **Undo**.
* **Removing apps** (Xbox Game Bar, preinstalled apps) deletes their data, so it is never ticked for you.
* Administrator rights are used only for a copy in Program Files, where other programs can't change it. That goes for
  the scheduled tasks too.
* **Deep Clean** asks before every action. Uninstalling an app, removing old updates and compressing Windows or a game
  can't be undone from BoostDeck.
* Deleted files cannot be undone; the confirmation says so. Duplicates and broken shortcuts go to the Recycle Bin
  (each duplicate is first compared byte for byte with the file that stays; a file that does not fit in the Recycle Bin is left where it is).
* Automatic RAM boost never runs while a full-screen game is in front.
* Log: `%ProgramData%\BoostDeck\log.txt`. BoostDeck sends no data to Eneua. Its only connection is to GitHub, for updates.

## Build

`BoostDeck.exe` is a small launcher (≈60 KB) that hosts the PowerShell scripts in its own process, so the app has its
own icon, taskbar entry, tray icon and single instance. Build it with the C# compiler that ships with Windows —
no SDK needed:

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1          # add -Icon to redraw the icon
powershell -ExecutionPolicy Bypass -File build.ps1 -Release # also writes the download, dist\BoostDeck-v<version>.exe
```

Without the exe, `BoostDeck.cmd` runs the same app through PowerShell. Command line:

```powershell
.\BoostDeck.ps1 -Scan          # print what would change, change nothing
.\BoostDeck.ps1 -NoElevate     # open without admin (preview only)
.\BoostDeck.ps1 -Lang en -Theme light
.\BoostDeck.exe --tray         # start hidden in the notification area
.\BoostDeck.exe --maintenance  # headless weekly cleanup (used by the scheduled task)
```

## Project layout

```
BoostDeck.exe / build.ps1   launcher and its build script
BoostDeck.ps1               UI (WPF) and command line
src/BoostDeck.Core.psm1     tasks: Detect / Apply, boost, games, deep clean, report
src/BoostDeck.Backup.psm1   backup store and undo (registry, services, scheduled tasks), shared by all modules
src/Search.cs               file search: lists the names on the fixed drives and searches them in memory
src/BoostDeck.Update.psm1   update check, download and SHA-256 comparison
src/BoostDeck.Gpu.psm1      GPU Optimizer: GPU detection and the per-vendor feature catalog
tests/                      Pester tests (Pester 3.4 ships with Windows): Invoke-Pester .\tests
src/Native.cs               memory lists, recycle bin, title bar, fast folder scans
src/Launcher.cs             PowerShell host, elevation, single instance
src/Setup.cs                the download: installer, updater and uninstaller in one exe
src/MainWindow.xaml         layout and styles
src/app.json                version number and repository address
lang/*.json                 translations (add a file to add a language)
games/*.json                game profiles (add a file to support a game)
```

To add a setting, call `Register-PBTask` in the core module with `Detect` and `Apply` script blocks and an `Icon`
(Segoe Fluent Icons code point), write settings through `Set-PBRegValue` / `Set-PBServiceStart` so they are backed
up, and add `task.<id>.title` / `task.<id>.desc` to every language file. Scripts stay ASCII-only: Windows PowerShell 5.1
misreads UTF-8 files without a BOM, so all text lives in the language files.

## Support and security

Questions, bugs and security reports: **support@eneua.com**. Please send security problems by e-mail, not as a public issue.

## Translations

Translations other than Turkish and English were written without a native-speaker review; corrections are welcome.

## License

[MIT](LICENSE)

---

### Türkçe

Önce gösteren, sonra onayınla uygulayan Windows bakım aracı. Ana sayfada tek tıkla **RAM'i boşalt**,
**GPU belleğini boşalt** ve tik kutulu **temizlik** listesi var; **Derin Temizlik** büyük uygulamaları, kopya
dosyaları ve sıkıştırılabilecek oyunları gösterir. **Oyun** sayfası Steam ve Epic oyunlarını bulur, her oyunu tek
tıkla optimize eder ve **Hızlandır ve Başlat** ile açar. [Son sürümden](https://github.com/eneuafordevelopers/BoostDeck/releases/latest)
tek exe'yi indir, çift tıkla ve dilini seç. Yeni sürümler arka planda iner ve BoostDeck kapanınca kurulur. Ayar değişikliklerinden önce geri yükleme noktası oluşturulur; ayarlar
**Ayarlar → Değişiklikleri Geri Al** ile geri alınır. Silinen dosyalar, kaldırılan uygulamalar ve sıkıştırma
BoostDeck'ten geri alınamaz.
Beğendiysen depoya ⭐ vermeyi unutma.
