# Changelog

## 1.1

* Automatic updates: BoostDeck looks at GitHub once a day, downloads a new version in the background, compares it with
  the release's SHA-256 and installs it when BoostDeck quits (or when it starts with Windows); settings and backups stay.
  If a file cannot be replaced, the old version is put back. Where Windows would ask for permission, or with the switch
  in Settings off, a card offers an Update button instead.
* Running the new exe over an older version only offers to update it: no language or folder questions.
* Find Files: a new page that finds files and folders by name while you type, on all fixed drives. Case, accents and the
  Turkish i letters don't matter; `*`, `?` and `folder\name` work. With administrator rights NTFS drives are listed
  straight from their file table (read-only). The list stays in memory while the page is used and is never saved or sent.
* Freeing memory is shown: a memory module drains like a liquid while RAM is freed, and the graphics card's tile and
  bar do the same after the driver restart. Both are left out when Windows' animation effects are off.
* The loading window, the scan and the changes being applied have a bar that fills with the steps that are done.
* New Year theme from December 20 to January 7: falling snow and a New Year card on Home, in six languages. The snow stands
  still while another window is in front or when Windows' animation effects are off, and it can be turned off in Settings.
* Terms of use 1.1: the privacy part describes the connection to GitHub. The terms are shown once more after the update.

## 1.0 — first public release

* One download, `BoostDeck-v<version>.exe`: a setup window asks for the language (the app does not ask
  again), shows the progress and can start BoostDeck; it adds it to Settings > Apps and updates it when run
  again. The portable zip is gone.
* Faster start: the window opens in about 2.7 s instead of 4.8 s, and an outline of the window with a moving bar
  shows at once while it loads. The status line says what the scan is checking (1/39 ...).
* Pages change with a short fade and rise (a fade only when Windows' animation effects are off).
* Follows Windows' Text size setting; confirmations use the app's look and name their action
  (Clean, Apply, Undo Changes); darker light-theme colours where contrast was below 4.5:1.
* Uninstall from Settings > Apps: choose whether to undo BoostDeck's changes first; its scheduled tasks,
  Start menu entry and folder are removed (six languages).
* Safer undo: the backup file is written atomically and never overwritten when it is damaged, an undo
  that fails stays in the backup to be tried again, and registry keys BoostDeck created are removed on undo.
* Deep Clean asks before every action (uninstall, old updates, compression, copies...) and says what can't be undone.
  A failed action now says so instead of "Done" (DISM, compact and powercfg exit codes are checked), and copies that
  could not be moved to the Recycle Bin are counted.
* Windows 10 and 11 only: setup, the app and the weekly cleanup stop with a message on older Windows, Windows Server
  and Wine, before anything is written. Uninstall works everywhere.
* A copy that does not fit in the Recycle Bin (too large, or a drive without one) is left where it is; it is never
  deleted for good. Copies are compared byte for byte first, and cleanup does not follow folder links.
* Removing apps (Xbox Game Bar, preinstalled apps) is no longer ticked by default, because it deletes their data.
* Administrator rights are used only for a copy installed in Program Files, for the app and for its scheduled tasks.
  A copy in a folder the user can write to stays in preview mode.
* Clean and Apply now work when only one item is selected; before, the button stayed off.
* Preinstalled apps that Windows refuses to remove are shown as failed instead of done.
* Check boxes and switches changed with Narrator or another assistive tool now count; before, the app kept the old choice.
* The restore point frequency setting is put back even when creating the restore point fails.
* Terms of use: shown on the first start (and after a new terms version), accepted with I Accept; the accepted
  version and time are saved in the settings. They can be read again in Settings > About.
* New icon: the lightning bolt is our own drawing.
* The publisher shown by Windows is Eneua Technologies.
* GPU Optimizer groundwork: GPU detection by PCI vendor id (NVIDIA, AMD, Intel) with real VRAM size and the
  vendor's driver version, and a feature catalog that offers only the features for the GPUs found.
* The game optimizer is marked as experimental (potion badge on the Gaming page, all six languages).
* Home: one-click RAM boost with background app list, GPU memory free (graphics driver restart),
  cleanup checklist with sizes, Deep Clean (large apps, Windows space, game compression, duplicates, large files).
* Games: Steam and Epic games found automatically; per-game Optimize / Undo (fullscreen optimizations,
  CPU priority, dedicated GPU), Boost & Play, automatic boost when a game starts.
  Profiles for Counter-Strike 2, Dota 2, PUBG, Apex Legends, GTA V, Fortnite, Forza Horizon 4,
  Resident Evil 4 and Car Mechanic Simulator 2018.
* Performance, Gaming, Graphics and Declutter pages: 26 previewed, reversible settings.
* System Report (read-only), weekly cleanup on a chosen day and time, start with Windows in the tray,
  automatic RAM boost above 85 %.
* Six languages, chosen on the first start; light, dark or follow-Windows theme.
* Restore point before changes, every original value backed up, full and per-game undo.
* Upgrading from "PC Bakim": backups, log, settings, scheduled tasks and the Start menu entry are carried over.
