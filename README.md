<div align="center">

<img src="src/app.png" width="96" alt="BoostDeck icon">

# BoostDeck

**Preview-first Windows cleanup, one-click RAM and GPU memory boost, and per-game optimization for Steam and Epic.**
Every change is shown before it is applied, the original value is backed up, and anything can be undone.

[![Release](https://img.shields.io/github/v/release/eneuafordevelopers/BoostDeck)](https://github.com/eneuafordevelopers/BoostDeck/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4)
[![Stars](https://img.shields.io/github/stars/eneuafordevelopers/BoostDeck?style=social)](https://github.com/eneuafordevelopers/BoostDeck/stargazers)

English · Türkçe · 简体中文 · Русский · Español · Português (Brasil) — light / dark / follows Windows

⭐ **If BoostDeck helps you, please star the repository.** It is the easiest way to help the project grow.

</div>

![Home](docs/home.png)

## Download

1. From the [latest release](https://github.com/eneuafordevelopers/BoostDeck/releases/latest), get one of:
   * **`BoostDeck-v1.0.0.exe`**, a single file. It unpacks the app to `C:\Program Files\BoostDeck` and starts it
     (delete that folder to remove the app).
   * **`BoostDeck-v1.0.0-win.zip`**, portable. Unzip it anywhere and run **`BoostDeck.exe`** inside.
2. Double-click it and accept the administrator prompt (without it, BoostDeck opens in preview mode).
3. Pick your language on the first start. You can change it later in Settings.

<img src="docs/welcome.png" width="520" alt="Language choice on the first start">

The exe files are not code-signed yet, so Windows SmartScreen may show "Windows protected your PC". Choose
**More info → Run anyway**, or build the exe yourself from the source (see [Build](#build)).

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

| Page | Settings (each one previewed, switched on by you, and undoable) |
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

## Safety

* **Scanning never changes anything.** Detection is read-only and works without admin rights.
* A **System Restore point** is created before settings are applied.
* The **original value** of every setting is saved to `%ProgramData%\BoostDeck\backup.json` before it is changed;
  if it cannot be saved, the setting is not touched. **Settings → Undo Changes** restores everything,
  and each game has its own **Undo**.
* Deleted files cannot be undone; the confirmation says so. Duplicates and broken shortcuts go to the Recycle Bin.
* Automatic RAM boost never runs while a full-screen game is in front.
* Log: `%ProgramData%\BoostDeck\log.txt`. Nothing is sent over the network.

## Build

`BoostDeck.exe` is a small launcher (≈60 KB) that hosts the PowerShell scripts in its own process, so the app has its
own icon, taskbar entry, tray icon and single instance. Build it with the C# compiler that ships with Windows —
no SDK needed:

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1          # add -Icon to redraw the icon
powershell -ExecutionPolicy Bypass -File build.ps1 -Release # also writes the release zip and exe to dist\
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
src/BoostDeck.Core.psm1     tasks: Detect / Apply, backup and undo, boost, games, deep clean, report
src/Native.cs               memory lists, recycle bin, title bar, fast folder scans
src/Launcher.cs             PowerShell host, elevation, single instance
src/Setup.cs                single-file release exe (unpacks the app and starts it)
src/MainWindow.xaml         layout and styles
src/app.json                version number and repository address
lang/*.json                 translations (add a file to add a language)
games/*.json                game profiles (add a file to support a game)
```

To add a setting, call `Register-PBTask` in the core module with `Detect` and `Apply` script blocks and an `Icon`
(Segoe Fluent Icons code point), write settings through `Set-PBRegValue` / `Set-PBServiceStart` so they are backed
up, and add `task.<id>.title` / `task.<id>.desc` to every language file. Scripts stay ASCII-only: Windows PowerShell 5.1
misreads UTF-8 files without a BOM, so all text lives in the language files.

## Credits

Ideas borrowed from popular open-source projects, reimplemented here in a small, reversible form:
[Mem Reduct](https://github.com/henrypp/memreduct) (standby list purge),
[BleachBit](https://github.com/bleachbit/bleachbit) (cache cleaning),
[Win11Debloat](https://github.com/Raphire/Win11Debloat) and [WinUtil](https://github.com/ChrisTitusTech/winutil) (declutter, End task),
[Czkawka](https://github.com/qarmin/czkawka) (duplicates),
[CompactGUI](https://github.com/IridiumIO/CompactGUI) (game compression).

Translations other than Turkish and English were written without a native-speaker review; corrections are welcome.

## License

[MIT](LICENSE)

---

### Türkçe

Önce gösteren, sonra onayınla uygulayan Windows bakım aracı. Ana sayfada tek tıkla **RAM'i boşalt**,
**GPU belleğini boşalt** ve tik kutulu **temizlik** listesi var; **Derin Temizlik** büyük uygulamaları, kopya
dosyaları ve sıkıştırılabilecek oyunları gösterir. **Oyun** sayfası Steam ve Epic oyunlarını bulur, her oyunu tek
tıkla optimize eder ve **Hızlandır ve Başlat** ile açar. [Son sürümden](https://github.com/eneuafordevelopers/BoostDeck/releases/latest)
zip'i indir, **`BoostDeck.exe`**'ye çift tıkla, ilk açılışta dilini seç. Ayar değişikliklerinden önce geri yükleme
noktası oluşturulur; hepsi **Ayarlar → Değişiklikleri Geri Al** ile geri alınır. Silinen dosyalar geri gelmez.
Beğendiysen depoya ⭐ vermeyi unutma.
