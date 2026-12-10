# Flashing and logs

[Back to the README](../README.md)

## How to flash

1. Back up your current `boot` partition.
2. Flash **one** kernel ZIP (`A325X-Aigis-BakaSU-...zip` or `A325X-Aigis-xxKSU-...zip`) with a custom recovery (TWRP / OrangeFox) or an AnyKernel3 flasher app.
3. Reboot, install the manager app of that flavor from the same release page (`BakaSU_...apk` for BakaSU, `KernelSU_...apk` for xxKSU; uninstall the other one), and install the modules below if you want them.

The ZIP only replaces the kernel inside `boot` and keeps your ramdisk.

In Android you can also flash it from the root manager: its kernel flasher, or "Open with" the manager on the ZIP. The modules inside the kernel ZIP keep their `module.prop` as `module.prop.in` (the installer renames it back first), so the manager sees a kernel ZIP and not a module ZIP. ZIPs from before 2026-12-08 open as the NoMount module there; use the manager's kernel flasher for those.

Recommended modules:

- [BRENE](https://github.com/rrr333nnn333/BRENE): the SUSFS userspace module I recommend. It keeps up with simonpunk's SUSFS.
- [HMA-OSS](https://github.com/frknkrc44/HMA-OSS): needed for BRENE's app hiding. BRENE's "Hide third party apps" (on by default) and "Hide all apps with uid >= 10000" options give the kernel the list of apps through the SUSFS priority UID filter (`susfs set_priority_uid_filter`); HMA-OSS does the userspace side, as BRENE notes next to those options.
- BakaSU flavor: its built-in SUSFS settings work on their own, but turn them off when you use BRENE so the two do not conflict.
- Not recommended: sidex15's susfs4ksu-module. It is not updated often and does not work with the latest SUSFS (simonpunk's or JackA1ltman's 4.14 port). Installing BRENE disables it (and susfs_manager, ReSuSFS); better remove it.

After writing the kernel, the ZIP also checks your modules (when `/data` is mounted and decrypted):

- **Companion module** (every kernel ZIP, unless the build was made with **Companion module** unticked): installs the root module `a325x_aigis_najip_companion` into `/data/adb/modules`. Open it from the root manager (it has a WebUI): power plans, a few kernel settings, a restart menu, logs and a pre-filled bug report. It changes nothing until you pick a plan. A newer one that you installed by hand is kept, and one you marked for removal in the manager is not put back. It needs no reboot of its own: flashed from the root manager (in Android), the kernel ZIP replaces the module while it runs, and the separate module ZIP installs the same way (hot install). The new kernel itself still starts at the next reboot. To keep it off, turn it off in the manager instead of removing it: a module that is turned off stays off after the next kernel flash, a removed one is installed again by the next flash. The same module is also a ZIP of its own (`A325X-Aigis-Najip-Companion-<version>.zip`) in the Actions artifacts of every build (not on the release page).
- **JPEG + BBR fix** (every kernel ZIP): installs the root module `a32-jpeg-bbr` into `/data/adb/modules`. One UI 9 ports turn on a vendor JPEG path (`ro.vendor.jpeg_decode_sw_opt=1`) that takes memory from the dma-buf heap `/dev/dma_heap/mtk_mm`. The Aigis kernel has that heap and the ROM labels it for SELinux (`dmabuf_system_heap_device`), but the A32 vendor has no permission line for it, so it stays root-only (`0600`) and photos show up blank (Telegram and others). The module gives it the permissions of Android's normal heap (`0444`, owner `system`) at every boot and keeps that path on. With a kernel without `mtk_mm` it falls back to Juan's (LumiROM) workaround, `debug.jpegfull.opt.switch=0`, which turns the path off. It also sets TCP back to BBR (the kernel default) after the vendor sets it to bic (also Juan's fix). Juan's odm zip `odm-9.0.0-JPEG-BBR-PARCHE_A325F` is not needed; the module overrides it. `tools/mtk-mm-test.sh` is the one-time test (no reboot) that found the fix. At every boot it first checks the ROM's own init/ueventd files: a part the ROM already does (an `mtk_mm` permission line, or setting BBR) is skipped, and when the ROM does both (for example LumiROM after my PR #39) the module does nothing and removes itself at the next reboot. Remove the module in the manager if you do not want it.

- **NoMount module** (every root kernel ZIP): NoMount is built into the kernel (there is no separate NoMount LKM any more). Its module, the `nm` tool with its boot scripts and WebUI, tells the driver what to do and must be the same NoMount version as the driver, so every kernel ZIP carries the module made for it (folder `nomount/`, no `.ko`). Every kernel has a **kernel ID** (in `build-info.txt`, line "Kernel ID (NoMount match)"), made from its kernel release, `.config` and symbol checksums; the module stores the ID of its kernel (`kernelId=` in its `module.prop`, also in its description).
  - An installed NoMount module with the same kernel ID is left as it is.
  - Any other NoMount module (from an older kernel, also the old LKM module) is replaced by the one in the ZIP. **Flashed in TWRP:** it is installed into `/data/adb/modules/nomount` right away and set as the metamodule. **Flashed in Android** (BakaSU/xxKSU manager, kernel flasher apps): the running module cannot be swapped, so the ZIP stages the new one the way the manager installs modules (`/data/adb/modules_update/nomount`, plus the new `module.prop` and an `update` marker in `modules/nomount`); at the next boot the root manager (ksud) puts it in place before any module runs. A module you disabled stays disabled.
  - Nothing is installed when another metamodule is installed (only one can be active) or when you marked NoMount for removal in the manager; the driver in the kernel then stays idle (without its module it changes nothing). `/data` must be decrypted.
  - The same module is a ZIP of its own in the Actions artifacts of the build (`NoMount-...-builtin-...zip`), to reinstall it from the manager without flashing the kernel again. It only works on the kernel it was made for, and has no update check of its own: NoMount is updated together with the kernel.

- **Companion app** (only kernel ZIPs built with the test fix `app-control`): the ZIP carries the app's APK and installs it where it can. Flashed in Android (root manager, kernel flasher app): at once. Flashed in recovery on a root kernel: at the next boot, by a one-time script in `/data/adb/service.d` that removes itself (the way Magisk installs its app). Flashed in recovery on the no-root kernel: nothing may install an app there, so the APK is copied to your **Download** folder; tap it in My Files and choose Install. To keep the ZIP from installing it, make the empty file `/data/adb/a325x_companion/no_app`. More: [The companion app and the kernel control](app-control.md).

### What the companion module and the app look like

The module's WebUI (root manager > the module > WebUI):

| Home | Restart menu | Advanced |
|---|---|---|
| <img src="images/webui-home.png" width="250" alt="The module's WebUI, Home: status and the power plan list"> | <img src="images/webui-restart.png" width="250" alt="The module's WebUI: the restart menu"> | <img src="images/webui-advanced.png" width="250" alt="The module's WebUI, Advanced: charging and the Custom plan's values"> |

The companion app (only with a kernel built with `app-control`):

| No-root kernel | Root kernel |
|---|---|
| <img src="images/app-no-root.png" width="250" alt="The app on a no-root kernel"> | <img src="images/app-root.png" width="250" alt="The app on a root kernel: a plan chosen here is set by the module"> |

Each picture is one screen of the Galaxy A32 4G (1080 x 2400 pixels at 420 dpi), dark theme, without Android's status bar. Drawn on a PC from the real WebUI page and the app's own layout, not photographed on a phone.

## The no-root kernel

`A325X-Aigis-NoRoot-...zip` is flashed the same way, from a custom recovery. It has no root manager, so step 3 does not apply, and it installs none of the modules above: nothing on the phone could load them. Before it writes anything, a Valhall GPU build checks that the ROM has the r32p1 GPU drivers and stops if not (see [Kernel details](kernels.md#no-root)). Root modules of an earlier root kernel are left where they are and do nothing.

## Collecting logs

`tools/collect-logs.sh` gathers everything needed to debug a bootloop or a root problem. It runs both in TWRP and in booted Android (as root).

1. Download it to the phone: [collect-logs.sh](https://raw.githubusercontent.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X/main/tools/collect-logs.sh) (long-press, "Download link"). It lands in `/sdcard/Download/`.
2. Run it:
   - TWRP: Advanced > Terminal, then `sh /sdcard/Download/collect-logs.sh`
   - Termux: `su -c sh /sdcard/Download/collect-logs.sh`
3. Logs are saved to `/sdcard/kernel-logs/<date-time>-twrp` (or `-android`), plus a `.tar.gz` of the same folder. Start with `summary.txt`: it shows which root (BakaSU or xxKSU) and SUSFS version the kernel reports, whether NoMount is loaded, the installed modules and manager apps, and the root/SUSFS/NoMount kernel messages. Send the `.tar.gz`, or `summary.txt` if it is too big.

After a bootloop, go straight to TWRP (Volume Down + Power, then Volume Up + Power, without powering off) so the crash log of the failed boot is still in memory. If `/sdcard` is not writable in TWRP, the script falls back to the SD card or `/data/local/tmp`.

For a failed build on GitHub (not the phone), see [Build log too long](building.md#build-log-too-long).
