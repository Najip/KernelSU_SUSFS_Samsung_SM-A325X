# Repo layout

[Back to the README](../README.md)

| Path | What it is |
|---|---|
| `.github/workflows/kernel.yml` | Kernel build and release (own PC by default) |
| `.github/workflows/upstream-check.yml` | Checks upstream for new commits and starts a build |
| `scripts/sources.conf` | Upstream repos, branches and config fragments |
| `scripts/prepare_sources.sh` | Downloads the sources and applies all patches |
| `scripts/build_kernel.sh` | Configures and compiles |
| `scripts/package_zip.sh` | Makes the AnyKernel3 ZIP and `build-info.txt` |
| `scripts/release_notes.py` | Release notes and README table |
| `tools/collect-logs.sh` | Log collector for TWRP and rooted Android (Termux) |
| `docs/xda-thread.txt` | XDA thread title and post #1 (BBCode), pasted by hand |
| `docs/xda-updates.txt` | Text of XDA post #3 (news, known issues, recommended modules), edited by hand |
| `scripts/xda_posts.py` | Makes `XDA-post2-changelog-<tag>.txt` and `XDA-post3-updates-<tag>.txt` (XDA posts #2 and #3, one file each) for every full Release |
| `scripts/telegram_post.py` | Makes `Telegram-post-<tag>.txt`, `.html`, and `.tg.html` (Telegram Markdown and HTML) for every full Release |
| `scripts/xda_changelog.py` | Turns the release notes into BBCode (used by `xda_posts.py`) |
| `tools/extract_log.py` | Makes a short version of a GitHub Actions build log (opens a file picker) |
| `patches/base/` | Turns Aigis into the BakaSU + SUSFS inline-hook layout or the xxKSU + SUSFS manual-hook layout, and the stock GPU option |
| `patches/kernelsu/` | Small changes to xxKSU itself (native wrappers, SUSFS lifecycle calls) |
| `patches/susfs/` | Small additions on top of JackA1ltman's SUSFS core files, and fixes for hooks that were not ported correctly to 4.14 |
| `anykernel/companion/`, `anykernel/companion-install.sh` | The companion module that every kernel ZIP carries (a copy of `module/` of [A325X-Aigis-Najip-Companion](https://github.com/Najip/A325X-Aigis-Najip-Companion); `SOURCE` says from which commit) and the part of the flasher that installs it |
| `scripts/sync_companion.sh` | Copies the module from a clone of its own repo into `anykernel/companion/` |
| `scripts/package_companion.sh`, `.github/workflows/companion.yml` | Makes the companion module ZIP; the workflow **Build Companion ZIP** makes only that ZIP, without a kernel |
| `scripts/test_fixes.py` | The test fixes and the commits that added them; turns the **Test fixes** box (names, `all`, commit SHA or link) into fix names |
| `scripts/susfs_hook_drift.py`, `configs/susfs-hook-baseline.txt` | Warns when Jack's patch gains or changes a hook that this tree does not have (the tree keeps its own copy of the hooks) |
| `patches/bakasu/` | Takes out the kernel's own SELinux hide hooks (BakaSU does them itself) |
| `patches/kernel/` | Network fix (UDP GSO, by Juan from LumiROM), flashlight fixes (SM5714, by aartzz), WiFi GRO flush fix, IPv4 list RX fix and the GPU frequency floor fix (Valhall build) |
| `configs/a325x-bakasu-susfs.config`, `configs/a325x-xxksu-susfs.config` | Options the finished kernel config must have (BakaSU / xxKSU) |
| `configs/test-kpti.config` | Config change of the test fix `kpti` (hangs at boot) |
| `patches/base/0001-aigis-legion-to-noroot.patch`, `configs/a325x-noroot.config`, `anykernel/noroot-install.sh` | The **No root** flavor: takes KernelSU and NoMount out of the kernel's build files, the options its config must have, and the flasher's checks and notes for it |
| `patches/kernel/0006-a325x-app-control.patch`, `configs/test-app-control.config` | Test fix `app-control`: the kernel control the companion app talks to (`/proc/<pid>/a325x_ctl`), see [app-control.md](app-control.md) |
| `companion-app/` | The companion app (APK, needs no root): power plan on the no-root kernel, ultra switch and tile, power menu, report an issue |
| `scripts/build_companion_app.sh` | Builds the app, runs its tests and checks the APK (package name, permissions, signature) |
| `anykernel/app-install.sh` | Flasher step that installs the companion app, or leaves its APK where it can be installed |
| `scripts/test_installers.sh` | Tests of `app-install.sh` and `noroot-install.sh` in a sandbox folder |
| `configs/bad-runs.txt` | Build Kernel runs whose kernel does not boot: never reused, promoted or published again |
| `configs/verified.json` | Commits pinned by the last successful `Promoted` build |
| `scripts/resolve_commits.py` | Picks the commits for Latest, Verified and Promoted |
| `scripts/promoted_source.py` | Finds and collects the `Latest` run that `Promoted` takes its files from |
| `scripts/build_nomount.sh` | Makes the NoMount module for a kernel with NoMount built in: the module ZIP of the same NoMount release, downloaded and checked, with no driver files |
| `scripts/nomount_release.py` | Finds a NoMount release (the newest, or a tag): its commit and its module ZIP |
| `scripts/bakasu_manager.py` | Finds the BakaSU Build Manager run of the BakaSU commit and downloads its APK |
| `scripts/kernel_id.sh` | Kernel ID that the flasher uses to check the NoMount module |
| `anykernel/nomount-check.sh`, `anykernel/valhall-install.sh`, `anykernel/jpeg-bbr-install.sh` | Flasher steps added after the kernel is written (NoMount check/install, Valhall drivers module, JPEG + BBR fix module) |
| `anykernel/rom-check.sh` | Flash-time ROM check, run after the kernel is written: reads the ROM's vendor and odm partitions (also a ROM flashed just before the kernel ZIP) and skips, or removes, the Valhall drivers module when the ROM already has the r32p1 GPU drivers (LumiROM 9.0.4 and newer), and the JPEG + BBR fix module when the ROM has both fixes |
| `anykernel/jpeg-bbr/` | The JPEG + BBR fix module (by Juan, LumiROM) that every kernel ZIP installs; `rom-check.sh` skips what the ROM already fixes and removes the module when the ROM has both |
| `configs/nomount-integrate.config` | Turns on NoMount built into the kernel (every root kernel) |
| `configs/` | Config fragments merged after the tree's own fragments |
| `docs/` | These pages (the README sources table is the only part updated automatically) |
| `docs/images/` | Pictures for the README and these pages, each one screen of the Galaxy A32 4G: 1080 x 2400 pixels at 420 dpi (411 x 914 dp), dark theme, Android's status bar left out. `app-*.png`: the companion app, drawn by its screenshot task (see `companion-app/README.md`). `webui-*.png`: the companion module's WebUI page in Chrome on a PC at that screen size, with the module's own script working on a folder that stands in for the phone |

My older builds (before BakaSU) and their files are in the [`xxksu` branch](../../../tree/xxksu). xxKSU itself is built on `main` again since 2026-11-26.
