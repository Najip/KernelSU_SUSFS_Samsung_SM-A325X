# The companion app and the kernel control

[Back to the README](../README.md)

This page is for anyone who wants to check what the companion app and its kernel part can do. Everything named here is in this repo:

| Part | Where |
| --- | --- |
| Kernel side | `patches/kernel/0006-a325x-app-control.patch` (one C file of about 700 lines, one line in `fs/proc/base.c`, its own description in `Documentation/a325x-ctl.txt`) |
| Switch that builds it | `configs/test-app-control.config` (`CONFIG_A325X_CTL=y`); off in every other build |
| The app | [`companion-app/`](../companion-app/README.md) (Kotlin, about 700 lines, no library besides the Kotlin standard library) |
| Installer part of the kernel ZIP | `anykernel/app-install.sh`, tests in `scripts/test_installers.sh` |

## What the app looks like

| No-root kernel | Root kernel |
| --- | --- |
| <img src="images/app-no-root.png" width="250" alt="The app on a no-root kernel: status, ultra switch, power plan list"> | <img src="images/app-root.png" width="250" alt="The app on a root kernel: a plan chosen here is set by the module"> |

| Ultra performance on | A kernel without the control |
| --- | --- |
| <img src="images/app-no-root-ultra.png" width="250" alt="The app with ultra performance switched on"> | <img src="images/app-other-kernel.png" width="250" alt="The app on a kernel without the control: only a note and Report an issue"> |

Each picture is one screen of the Galaxy A32 4G (1080 x 2400 pixels at 420 dpi) without Android's status bar, drawn on a PC from the app's own layout (see [companion-app/README.md](../companion-app/README.md)). What does not fit on one screen is reached by scrolling; the power menu opens from the symbol at the top right.

On a root kernel the plans and the full restart menu are in the companion module's WebUI:

| Home | Restart menu |
| --- | --- |
| <img src="images/webui-home.png" width="250" alt="The module's WebUI, Home: status and the power plan list"> | <img src="images/webui-restart.png" width="250" alt="The module's WebUI: the restart menu"> |

## Status

Not booted on a phone yet. It is a **test fix** named `app-control`: write that name in the **Test fixes** box of Build Kernel (release type `CI`). A kernel built without it has none of this code, and no kernel ZIP carries the app then.

## What it is for

The companion module needs root. The app does not: it asks the kernel directly, through one file, for

- one of five fixed **power plans**,
- **ultra performance** on or off (also from a quick settings tile),
- a **restart** (normal, recovery, download mode) or power off.

That is all the kernel part can do. There is no way to pass it a number, a path or a command: a request is a word from a fixed list.

## How an app without root reaches the kernel

Android lets every program read and write the files of its own `/proc/<pid>` folder, and denies apps almost everything else in `/proc` and `/sys`. The control is a file in that folder: `/proc/self/a325x_ctl`. No change to the ROM or its SELinux policy is needed, and nothing in SELinux is switched off.

The file is the same in every process's folder. Who is asking is decided from the calling process, never from the `<pid>` in the path.

## Who the kernel answers

| Caller | Allowed |
| --- | --- |
| root (uid 0) | yes |
| the adb shell (uid 2000) | yes (it can restart the phone anyway) |
| the companion app | yes, after the check below |
| any other app or program | no: every write gives "Permission denied", a read shows three lines (`version`, `root`, `allowed=0`) |

The check for the app (`ctl_fd_is_app_dir` in the patch): the app opens its own data folder and writes `auth <number of that open file>`. The kernel accepts when that open file is a folder

- on the filesystem that `init` has mounted at `/data`,
- named `io.github.najip.a325x.companion`,
- at `data/<name>` or `user_de/0/<name>` on that filesystem (in Android: `/data/data/<name>`, `/data/user_de/0/<name>`),
- owned by the caller's user id.

Only Android's installer creates those folders: one per installed package name, owned by that package's user id. The kernel looks at the open file itself (which filesystem, its name, its parent folders, its owner), so a private mount namespace or a folder with the same name on an SD card does not pass.

**What this trusts:** Android's rule that a package name belongs to one installed app. The kernel does not check who signed the app. If someone else builds an app with this package name and the user installs it *instead of* the real one, the kernel accepts it. Android does not let it replace the real app while that is installed (different signature). What such an app could then do is the list above: pick a plan, switch ultra, restart the phone.

Only the phone's main user is accepted. In a second user, a work profile or a cloned app, the app shows "The kernel did not accept the app".

**One more rule for every caller:** a request counts only when it comes from the user id that opened the control file (`ctl_is_opener` in the patch). An app could open its own control file and hand it to a program with rights, for example as the place where a root program writes its output. Such a write is refused, also when the writer is root. Without this rule a line of that output could count as a request from root.

## What a plan changes

Each plan is a row of a table in the C file, the same numbers as the companion module's plans:

| Plan | Little cores max | Big cores max | Little min | Big min | GPU max | GPU min | GPU headroom |
| --- | --- | --- | --- | --- | --- | --- | --- |
| default | - | - | - | - | ROM's | kernel's | ROM's |
| battery | 1625 MHz | 1800 MHz | - | - | 875 MHz | kernel's | ROM's |
| balanced | 1800 MHz | 1900 MHz | - | - | 950 MHz | kernel's | ROM's |
| performance | - | - | - | - | - | kernel's | 50 % |
| ultra | - | - | 1100 MHz | 1443 MHz | - | 875 MHz | 50 % |

They are set with the functions behind knobs that root already has (`/proc/ppm/policy/hard_userlimit_*`, `/sys/kernel/ged/hal/custom_upbound_gpu_freq`, `custom_boost_gpu_freq`, `dvfs_margin_value`). A limit is always a step of the existing CPU and GPU tables.

**Heat protection is not touched.** The thermal limits are separate policies with a higher priority in both the CPU and the GPU code; a plan cannot raise them or switch them off. This is the same rule as in the companion module.

Not part of these plans, unlike the module's: the quicker CPU ramp and the heat guard. Both need root.

A plan is not kept over a restart. The app sets the chosen plan again after boot (ultra is not set again: it is meant for short bursts).

## Restarts

On a kernel without root there is no program that may restart Android the usual way. So the kernel does it itself: it writes the request to the kernel log, writes all unsaved file data to disk (`sys_sync`), and half a second later calls `kernel_restart()` (nothing, `recovery` or `download`) or `kernel_power_off()`. **Apps are not closed one by one first**, as the phone's own power menu does: what an app has not saved yet is lost. The app says so before it asks.

On a root kernel the companion module does the restart, the normal way.

## Kernels with a root manager

The companion module (root) writes `agent 1` to the file and keeps it open. From then on the kernel sets no limit and restarts nothing by itself: a request is stored, the module (asleep in `wait`) is woken and carries it out with its own code, then tells the kernel what is active. So the module and the kernel never both write the limits. When the module stops, the kernel answers by itself again.

In the app, on a root kernel with the module attached, everything works: plans, the ultra switch, the tile and the power menu. A plan chosen in the app is carried out by the module (with its heat guard), and the module says which plan is in use, so the app and the module's WebUI always show the same one. The WebUI notices a plan set from the app within a few seconds. The module's Custom plan is chosen in the WebUI only; the app then shows "Custom" as the active plan.

On a root kernel where the module is not running (not installed, turned off), the plan list is greyed out: the ultra switch, the tile and the power menu still work, done by the kernel itself.

## What runs at boot

Nothing. The kernel part has no start-up code: every action begins with a write to the file. If it had a bug, it could only show when the app (or `adb shell`) writes.

## Try it by hand

With a kernel built with `app-control`, from a PC:

```sh
adb shell cat /proc/self/a325x_ctl          # the state
adb shell 'echo plan battery > /proc/self/a325x_ctl'
adb shell 'echo ultra 1 > /proc/self/a325x_ctl'
adb shell 'echo plan default > /proc/self/a325x_ctl'
```

`dmesg | grep a325x_ctl` (root, or `adb shell dmesg` where allowed) shows each plan change with the user id that asked.

## The app on the phone

- One permission: run at startup. No internet permission.
- "Report an issue" opens the browser with the bug report form filled in; the app itself sends nothing.
- The build fails if the permission list changes (`scripts/build_companion_app.sh`).

## How the kernel ZIP installs the app

When a kernel is built with `app-control`, its ZIP carries the APK (folder `app/`) and `anykernel/app-install.sh` runs after the kernel is written:

| Where the ZIP is flashed | What happens |
| --- | --- |
| In Android (root manager, kernel flasher app) | The installer runs as root there: the app is installed at once. |
| Recovery, root kernel | Android is not running. The APK is left in `/data/adb/a325x_companion/app` with a one-time script in `/data/adb/service.d`. The root manager runs it at the next boot: it installs the app, then removes itself and the APK. This is how Magisk installs its own app. |
| Recovery, no-root kernel | Nothing on the phone may install an app at boot. The APK is copied to the **Download** folder; open My Files, tap it, choose Install. |

If an install does not work (for example the installed app was signed with another key), the APK is copied to Download as well and the reason is shown. To keep the ZIP from installing the app, make the empty file `/data/adb/a325x_companion/no_app` (root kernels).

A build without a signing key is signed with a throw-away key and named `...-testkey.apk`. Android will not install it over an app signed with another key: uninstall the old one first.
