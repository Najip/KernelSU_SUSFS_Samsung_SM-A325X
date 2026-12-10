# KernelSU_SUSFS_Samsung_SM-A325X

![Aigis Kernel — BakaSU / xxKSU + SUSFS 2.4.0 for Samsung Galaxy A32 4G](assets/banner-xda.png)

Android kernel for Samsung Galaxy A32 4G (SM-A325x series, codename `a32`, MediaTek MT6768): the **Aigis** kernel by SlamZDank in two root flavors, [BakaSU](https://github.com/Baka-SU/BakaSU) or [xxKSU](https://github.com/Najip/xxKSU) by backslashxx (both KernelSU forks for non-GKI kernels), with SUSFS by simonpunk ported to non-GKI by JackA1ltman, and NoMount. Tested only on: SM-A325F on LumiROM 9 (Android 17).

XDA thread: [[KERNEL][A325F/M/N][STABLE] KernelSU (BakaSU / xxKSU) + SUSFS 2.4.0 + NoMount](https://xdaforums.com/t/kernel-a325f-m-n-stable-kernelsu-bakasu-v4-2-0-rc3-xxksu-v3-3-1-mojito-susfs-v2-4-0-nomount-v2-3-1.4809753/)

This repo stores no kernel source. The GitHub Actions workflows download every source fresh, patch it and build a flashable ZIP.

## What the kernel gets

- Two root flavors, one kernel ZIP each. Flash one of them and install its manager app; both managers are in every release:
  - **BakaSU**, from its `main` branch, with its SUSFS inline hooks (calls compiled into the kernel, the fastest style that works with SUSFS). The manager is the BakaSU build of the same BakaSU commit.
  - **xxKSU** by backslashxx, from the `sync-mojito` branch of [Najip/xxKSU](https://github.com/Najip/xxKSU), with manual hooks next to the SUSFS hooks. The manager comes from the matching Najip/xxKSU release.
- SUSFS v2.4.0: the core files (`fs/susfs.c`, `susfs.h`, `susfs_def.h`) come from JackA1ltman's patch. All features on: sus path, sus mount, sus kstat, spoof uname, spoof cmdline, open redirect, sus map, priority UID filter, hide symbols, logging.
- Upstream NoMount, built into the kernel (no separate LKM). NoMount comes from its newest release: the driver is built from that release's commit, and the kernel ZIP carries that release's own module (the `nm` tool, scripts and WebUI, without the `.ko` files) and installs or replaces it when you flash.
- Valhall GPU with Aigis' drivers module (default), or the stock A32 GPU. Aigis' own CPU/GPU tuning. The ZIP checks your ROM and skips the drivers module when the ROM already has the Valhall r32p1 drivers (LumiROM 9.0.4 and newer), and the JPEG + BBR fix module when the ROM has those fixes.
- Network fix by Juan (LumiROM): UDP-only GSO for IPv4 and IPv6, ticked by default. No LTO.
- Flashlight fixes by aartzz: the torch no longer turns itself off after the flash timeout, and the camera's flash fault check gets an answer (no more "No such command" log spam). Always on.
- JPEG + BBR fix: every kernel ZIP installs the small root module `a32-jpeg-bbr`. It fixes blank JPEG photos in Telegram and other apps on One UI 9 ports by letting apps use the kernel's `mtk_mm` memory heap, and keeps TCP on BBR (the vendor switches it to bic). It skips what the ROM already fixes and removes itself once the ROM has both. Based on Juan's (LumiROM) fix.
- Built by `Najip@github`: shown in `/proc/version`, `uname -a` and About phone. The **uname tag** (default `-forkby-gh.Najip`) is added to `uname -r`.

Details: [Kernel details](docs/kernels.md).

## Companion module and app

Every root kernel ZIP installs the **companion module**: power plans with a heat guard, a Custom plan, a few kernel settings, a restart menu, logs and a pre-filled bug report. It has a WebUI that opens from the root manager and changes nothing until you pick a plan. More: [Flashing](docs/flashing.md).

| Home | Restart menu | Advanced |
|---|---|---|
| <img src="docs/images/webui-home.png" width="250" alt="The module's WebUI, Home: status and the power plan list"> | <img src="docs/images/webui-restart.png" width="250" alt="The module's WebUI: the restart menu with restart, recovery, download mode, safe mode and power off"> | <img src="docs/images/webui-advanced.png" width="250" alt="The module's WebUI, Advanced: charging and the Custom plan's values"> |

The **companion app** needs no root: power plans, an ultra performance switch with a quick settings tile, and a power menu. On the [no-root kernel](docs/kernels.md#no-root) (a third flavor without any root, built on request) the kernel sets the plan; on a root kernel the module does, and the app and the module show the same plan. It is a test for now: only a kernel built with the test fix `app-control` has the part it talks to. Everything about it: [The companion app and the kernel control](docs/app-control.md).

| No-root kernel | Root kernel |
|---|---|
| <img src="docs/images/app-no-root.png" width="250" alt="The app on a no-root kernel: status, ultra switch and the power plan list"> | <img src="docs/images/app-root.png" width="250" alt="The app on a root kernel: a plan chosen here is set by the module"> |

Each picture is one screen of the Galaxy A32 4G (1080 x 2400 pixels at the phone's 420 dpi), in the dark theme and without Android's status bar. They are drawn on a PC from the real WebUI page and the app's own layout; no phone was used for them.

## Why there are two root flavors

This kernel started with xxKSU. On 2026-11-23 it moved to BakaSU only, and xxKSU was dropped after backslashxx's `backslashxx/KernelSU` repository was taken down. That was too quick: backslashxx kept improving xxKSU's kernel side inside the [ximi-mojito kernel tree (`personal` branch)](https://github.com/ximi-mojito/android_kernel_xiaomi_mojito/tree/personal).

Since 2026-11-26 xxKSU is back next to BakaSU:

- [Najip/xxKSU](https://github.com/Najip/xxKSU) branch `sync-mojito` follows those mojito updates every day, builds the matching xxKSU manager and publishes it as a release. backslashxx's last commit from his own repo stays untouched on its `final` branch.
- If `backslashxx/KernelSU` comes back, the sync switches back to it by itself.
- Each new xxKSU release starts a pre-release build of this kernel (both flavors) right away. Every full Release has both kernel ZIPs and both manager apps.

Which one to pick: both use the same Aigis kernel, SUSFS and NoMount; only the root part and its manager differ. Pick the one you like, and install only the manager that matches the kernel you flashed.

## Sources used

This table is refreshed automatically each time a full Release is published.

<!-- SOURCES:START -->
Last release: [build-20261129-158](../../releases/tag/build-20261129-158)

| Part | Used by | Source | Branch / version | Commit | Commit date |
|---|---|---|---|---|---|
| Kernel | Both kernels | [SlamZDank/Aigis-Kernel-A32](https://github.com/SlamZDank/Aigis-Kernel-A32) | `bpf-5.15-legion`, Linux 4.14.357 | [`eceab939daef`](https://github.com/SlamZDank/Aigis-Kernel-A32/commit/eceab939daefb0a98fc1f015a0ad5e6249c7075a) | 2026-11-29 |
| BakaSU (root) | Aigis (BakaSU) | [Baka-SU/BakaSU](https://github.com/Baka-SU/BakaSU) | `main`, KSU_VERSION 35292, tag v4.2.0-rc3 | [`6a9851e06ef5`](https://github.com/Baka-SU/BakaSU/commit/6a9851e06ef5173af3f9b4c22231817bec5bb828) | 2026-11-29 |
| xxKSU (root) | Aigis (xxKSU) | [Najip/xxKSU](https://github.com/Najip/xxKSU) | `sync-mojito`, KSU_VERSION 32733, tag v3.3.1-xx-20261128-a48116fd | [`a48116fd57e3`](https://github.com/Najip/xxKSU/commit/a48116fd57e31b6726b41b63bb8415611fa1ab80) | 2026-11-28 |
| SUSFS patch | Both kernels | [JackA1ltman/NonGKI_Kernel_Build_2nd](https://github.com/JackA1ltman/NonGKI_Kernel_Build_2nd) | `mainline`, SUSFS v2.4.0, `Patches/Patch/susfs_patch_to_4.14.patch` | [`e2778a3083ec`](https://github.com/JackA1ltman/NonGKI_Kernel_Build_2nd/commit/e2778a3083ec63658e7cd3927f5362786bb8d339) | 2026-11-29 |
| BakaSU manager app | Aigis (BakaSU) | [Baka-SU/BakaSU](https://github.com/Baka-SU/BakaSU) | Actions build [Build Manager #3851](https://github.com/Baka-SU/BakaSU/actions/runs/46228091503), `BakaSU_v4.2.0-rc3_35292-arm64-v8a-release.apk` | [`6a9851e06ef5`](https://github.com/Baka-SU/BakaSU/commit/6a9851e06ef5173af3f9b4c22231817bec5bb828) | 2026-11-29 |
| xxKSU manager app | Aigis (xxKSU) | [Najip/xxKSU](https://github.com/Najip/xxKSU) | Release [v3.3.1-xx-20261128-a48116fd](https://github.com/Najip/xxKSU/releases/tag/v3.3.1-xx-20261128-a48116fd), `KernelSU_v3.3.1-xx-20261128-a48116fd_32748-release.apk` | [`a48116fd57e3`](https://github.com/Najip/xxKSU/commit/a48116fd57e31b6726b41b63bb8415611fa1ab80) | 2026-11-28 |
<!-- SOURCES:END -->

Other parts (pinned in this repo):

| Part | Source | Version |
|---|---|---|
| Toolchain | ZyC Clang 14.0.6 (as the Aigis CI builds it), or AOSP Clang prebuilt clang-r450784d with **Compiler** `main` | see `scripts/zyc_clang14.conf`, `scripts/aosp_clang14.conf` |
| Flasher | The Aigis tree's own `AnyKernel` folder (AnyKernel3) | from the kernel commit |
| NoMount (built into the kernel, and its module) | [maxsteeel/nomount](https://github.com/maxsteeel/nomount) | its newest release (default) or a release tag chosen when you run the workflow; the driver is built from that release's commit and its module is that release's own ZIP |

Upstream repos and branches are set in `scripts/sources.conf`.

## Quick start

1. **Build**: on GitHub, open **Actions** > **Build Kernel** > **Run workflow**, keep the defaults and press **Run workflow**. Download the kernel ZIP from **Artifacts** when it is green. Or take a ready ZIP from [Releases](../../releases).
2. **Flash**: back up `boot`, flash the kernel ZIP in TWRP / OrangeFox (it also installs the matching NoMount module), reboot, and install the manager app of the flavor you flashed (`BakaSU_...apk` for the BakaSU ZIP, `KernelSU_...apk` for the xxKSU ZIP, both on the release page). Recommended modules: BRENE for SUSFS (on BakaSU, turn off its built-in SUSFS settings when you use it) and HMA-OSS, which BRENE needs for hiding apps (SUSFS priority UID filter), see [Flashing](docs/flashing.md). Uninstall any other KernelSU manager app first.

## More docs

| Page | What it covers |
|---|---|
| [Kernel details](docs/kernels.md) | The Aigis kernel with BakaSU or xxKSU: GPU, compiler, hooks, version, manager |
| [Building](docs/building.md) | Every Build Kernel option, the artifacts, and building only the NoMount module |
| [Commit modes and releases](docs/commit-modes.md) | `Latest`, `Verified`, `Promoted`, pre-releases and full Releases |
| [Upstream check](docs/upstream-check.md) | The automatic check for new upstream commits, and which commits it ignores |
| [Flashing and logs](docs/flashing.md) | Flashing, the NoMount check in the flasher, collecting phone logs and shortening build logs |
| [The companion app and the kernel control](docs/app-control.md) | The no-root app and its kernel part: what it can do, who may use it, how to check it |
| [Repo layout](docs/repo-layout.md) | What each file and folder in this repo is |
| [Licenses](docs/licenses.md) | This repo's license and the license of every upstream part |

## Credits

- [SlamZDank/Aigis-Kernel-A32](https://github.com/SlamZDank/Aigis-Kernel-A32): the kernel tree (Aigis).
- [Baka-SU/BakaSU](https://github.com/Baka-SU/BakaSU): root on `main` (kernel part and manager app).
- backslashxx for xxKSU, the second root flavor (kernel part and manager app). His kernel-side updates are synced from [ximi-mojito/android_kernel_xiaomi_mojito](https://github.com/ximi-mojito/android_kernel_xiaomi_mojito/tree/personal) into [Najip/xxKSU](https://github.com/Najip/xxKSU) (`sync-mojito`); xxKSU also powered the first A32 builds.
- [simonpunk/susfs4ksu](https://gitlab.com/simonpunk/susfs4ksu): SUSFS, and [JackA1ltman/NonGKI_Kernel_Build_2nd](https://github.com/JackA1ltman/NonGKI_Kernel_Build_2nd) for the non-GKI 4.14 port.
- [maxsteeel/nomount](https://github.com/maxsteeel/nomount): NoMount (built into the kernel) and its module; [maxsteeel/lkmloader](https://github.com/maxsteeel/lkmloader) loaded it in earlier builds.
- [osm0sis/AnyKernel3](https://github.com/osm0sis/AnyKernel3): flashable ZIP.
- Juan (LumiROM): the network fix (UDP GSO), the mzggr tuning (earlier builds), the BBR fix and the first JPEG fix.
- [aartzz](https://github.com/samsung-mt6768-aosp/android_kernel_samsung_mt6768/tree/sm5714-fix): the SM5714 flashlight fixes.
- SlamZDank also for the `mtk_mm` memory heap in Aigis and for finding the real cause of the blank JPEGs.

## License

[GPL-2.0-only](LICENSE), the same license as the Linux kernel. You may fork, build, change and share this repo under the same license. Upstream parts keep their own licenses, see [Licenses](docs/licenses.md).
