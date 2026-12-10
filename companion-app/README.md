# A325X Companion (the app)

A small Android app for the A325X Aigis kernels of this repo. It needs **no root**.

What it does:

- **Power plan**: Default, Battery saver, Balanced, Performance. On the no-root kernel the kernel sets it; on a root kernel the companion module does.
- **Ultra performance**: a switch in the app and a quick settings tile ("control center"). Works with and without root.
- **Power menu** (top right): restart, recovery, download mode, power off. On a root kernel also fastboot, safe mode, Android-only restart and SystemUI restart.
- **Report an issue**: opens the bug report form in the browser with the kernel, ROM and plan filled in.

| No-root kernel | Root kernel | Ultra on | Another kernel |
| --- | --- | --- | --- |
| <img src="../docs/images/app-no-root.png" width="200" alt="The app on a no-root kernel: status, ultra switch and the power plan list"> | <img src="../docs/images/app-root.png" width="200" alt="The app on a root kernel: a plan chosen here is set by the module"> | <img src="../docs/images/app-no-root-ultra.png" width="200" alt="The app with ultra performance switched on"> | <img src="../docs/images/app-other-kernel.png" width="200" alt="The app on a kernel without the control"> |

On a **root kernel** the companion module carries out the plan you choose in the app (with its heat guard), and both always show the same plan. The module's Custom plan is chosen in the module. If the module is not running, the plan list is greyed out; the ultra switch, the tile and the power menu still work.

On a kernel **without the control** (any other kernel) the app only shows that, and "Report an issue".

## How it talks to the kernel

Through one file: `/proc/self/a325x_ctl`. Every Android app may read and write the files of its own `/proc` folder, so no root and no change to the ROM is needed. The kernel side is `patches/kernel/0006-a325x-app-control.patch`; everything about it (who may use it, what can be asked, what it never does) is in [docs/app-control.md](../docs/app-control.md).

The app sends single words from a fixed list (`plan balanced`, `ultra 1`, `reboot recovery`). All numbers (CPU and GPU limits) are in the kernel, not in the app.

## What the app may do on the phone

- One permission: **run at startup** (`RECEIVE_BOOT_COMPLETED`). After a restart it sets the chosen plan again, because the kernel does not keep it.
- **No internet permission.** "Report an issue" only opens the browser.
- No library besides the Kotlin standard library. No analytics, no ads.
- It keeps two values: the chosen plan and the ultra switch.

The build checks the permission list: if a change adds a permission, `scripts/build_companion_app.sh` fails.

## The code

Everything is in `app/src/main/java/io/github/najip/a325x/companion/`:

| File | What it is |
| --- | --- |
| `KernelCtl.kt` | Opens the control file, shows the kernel that this is the app, sends a request, reads the state |
| `KernelStatus.kt` | Reads the kernel's `key=value` lines |
| `Kernel.kt` | "Read the state", "send one request", "set the plan again after a restart" |
| `MainActivity.kt` | The window: kernel calls (off the main thread), power menu, report |
| `MainScreen.kt` | Draws the screen from the kernel's state |
| `UltraTileService.kt` | The quick settings tile |
| `BootReceiver.kt` | Runs after a restart |
| `Plans.kt`, `Reboots.kt` | The names shown for plans and restarts |
| `IssueReport.kt` | Builds the link for "Report an issue" |
| `Saved.kt` | The two saved values |

## Build it

You need a JDK (17 or newer), Gradle 8.9 or newer and the Android SDK (`ANDROID_HOME`). The repo has no Gradle wrapper, so no program file is checked in.

```sh
bash scripts/build_companion_app.sh out/
```

It runs the unit tests and lint, builds the release APK, checks it (package name, permissions, signature) and prints its path. In GitHub Actions: **Build Companion ZIP** builds it alone; **Build Kernel** builds it and puts it into the kernel ZIP when the kernel has the control.

Without a signing key the APK is signed with the debug key of the machine that builds it and is called `...-testkey.apk`. Android does not install an APK over one signed with another key: uninstall the old one first.

Next to the APK the build writes `app-info.txt`: the APK's SHA-256, its permissions and the SHA-256 of the certificate it was signed with. To check an APK you got from somewhere: `apksigner verify --print-certs <the apk>` must show the same certificate as a build you trust.

Pictures of the screen, drawn on the PC without a phone. Each is one screen of the Galaxy A32 4G: 1080 x 2400 pixels at the phone's 420 dpi (411 x 914 dp), dark theme, Android's status bar left out. The same task checks the layout at that size and fails when something that is tapped is smaller than 48 dp, a text is cut off, or something is wider than the screen:

```sh
cd companion-app
gradle -Pscreenshots -Pandroid.useAndroidX=true :app:recordPaparazziDebug
# pictures: app/src/test/snapshots/images/
```

## Install it

The kernel ZIP installs it while flashing when that is possible (see [docs/app-control.md](../docs/app-control.md)). By hand: copy the APK to the phone, tap it in My Files and choose Install.
