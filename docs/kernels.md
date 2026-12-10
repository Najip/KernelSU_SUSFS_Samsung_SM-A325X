# Kernel details

[Back to the README](../README.md)

One kernel, Aigis, is built in two root flavors: **BakaSU** and **xxKSU**. The **Root flavor** option of Build Kernel picks one or both (default: both); a full Release always has both. Each flavor gets its own kernel ZIP, NoMount module and manager app.

A third choice, **No root**, builds the same kernel with no root at all (see [No root](#no-root)). It is new and only built on request, with release type `CI`.

## Aigis kernel

- The [Aigis kernel by SlamZDank](https://github.com/SlamZDank/Aigis-Kernel-A32) from its default branch `bpf-5.15-legion` (BPF backports and the Android 15+ `netbpfload` workaround), with the SUSFS hooks of its `bpf-5.15-legion-susfs` branch.
- Aigis keeps its own CPU/GPU tuning.
- Fixes on top of Aigis, in every build (each one booted on a real phone first): WiFi packets held for GRO are delivered when the throughput drops (`patches/kernel/0003`), the IPv4 list receive path delivers each packet once (`0004`), the GPU floor is a frequency and adjustable (`0005`, Valhall build), four SUSFS hooks that were not ported correctly to 4.14 are fixed (`patches/susfs/0002`), and the config has nl80211 testmode on and nf_tables off (both as in the stock A32 config) and slab freelist hardening (`configs/a325x-*.config`).
- **Test fixes** (empty by default): a fix that has not booted on a real phone yet is in the repo but left out of normal builds. Name it in the **Test fixes** box, or give the commit that added it (SHA, short SHA or commit link), to build a kernel with it (release type `CI` only). Once it is proven on a phone it moves into every build. `scripts/test_fixes.py --list` shows them. Right now there is one:
  - `app-control`: the kernel control the companion app talks to (`/proc/<pid>/a325x_ctl`, `patches/kernel/0006`, `configs/test-app-control.config`). The app, which needs no root, can then ask the kernel for a power plan, the ultra switch or a restart; the kernel ZIP carries the app and installs it. Everything about it, written for checking: [The companion app and the kernel control](app-control.md). Not booted on a phone yet. It runs nothing at boot.
  - `kpti` (by name only; its commit and `all` leave it out): KPTI on, Meltdown protection for the two Cortex-A75 cores (`configs/test-kpti.config`). **It hangs at boot** (6 Dec 2026): the build that had it hung when the kernel started `init`, the first program; CPU 0 stopped answering at that moment and the watchdog restarted the phone about every 50 seconds. The same build without it boots. Samsung's own config for this phone has KPTI off as well.
- **Valhall GPU** (ticked by default, allowed with every release type): ticked = the Aigis Valhall r32p1 setup with their GPU tuning. There is one ZIP, which writes the r32p1 dtb and also installs their [Valhall drivers module](https://github.com/SlamZDank/Aigis-Kernel-A32/releases/download/GPU-Update/A32-Mali-Valhall-Drivers-KSU-Module.zip) (no kernel-only ZIP). ZIP names get `-vgpu`. Unticked = stock A32 GPU (`patches/base/0002-aigis-stock-gpu.patch`).
- **Compiler**: `aigis` (default) = ZyC Clang 14.0.6 the way the Aigis CI builds it; `main` = AOSP Clang 14 (ZIP names get `-aospclang`).
- Config: `a32_slamzdank_defconfig` + `bakasu-aigis.config` (the Aigis BakaSU setup) + the GPU fragment, then checked against `configs/a325x-bakasu-susfs.config` (BakaSU) or `configs/a325x-xxksu-susfs.config` (xxKSU).

## BakaSU

- BakaSU branch: `main` by default, set in the **BakaSU branch** box of Build Kernel (any branch of Baka-SU/BakaSU; the run stops if it does not exist). The upstream check always watches `main`.
- Hook style: SUSFS inline hooks, always. BakaSU has three styles: tracepoint (GKI 2 kernels only, not this phone), manual, and SUSFS inline. With SUSFS, BakaSU only allows the inline style: the hooks are calls compiled into the kernel, no run-time patching, and it is the fastest one. The build fails if BakaSU's own check reports a missing or wrong hook.
- The base patch `patches/base/0001-aigis-legion-to-bakasu-susfs.patch` puts the 4.14 SUSFS inline hooks into the Aigis tree in the places BakaSU expects. `patches/bakasu/0001-bakasu-auto-selinux-hide.patch` takes out the kernel's own SELinux hide hooks, since BakaSU (from 16 Nov 2026) hooks those places itself on 4.14. BakaSU itself is not patched (its build refuses a changed copy).
- Version: BakaSU counts it from its git history (for example version code 35284, `v4.2.0-rc3-a049dee8`), so the manager shows the kernel as matching.
- Manager app: taken from the BakaSU **Build Manager** run made from the same BakaSU commit (the `arm64-v8a` APK, under its original name). If that commit has no manager build (BakaSU only builds the manager when the app or kernel code changes), the newest earlier one is used and the run shows a warning.
- NoMount: built into the kernel. Its module (`NoMount-...-builtin-4.14-aigis-bakasu-...zip`: the `nm` tool, scripts and WebUI, no `.ko`) is the module ZIP of the same NoMount release (without its `.ko` files) and travels inside the kernel ZIP. Modules made for other kernels do not fit; the flasher replaces them.

## xxKSU

- Source: [Najip/xxKSU](https://github.com/Najip/xxKSU), branch `sync-mojito` (set in `scripts/sources.conf`, kernel `aigis-xxksu`). That branch follows backslashxx's kernel-side xxKSU updates from the [ximi-mojito kernel tree (`personal` branch)](https://github.com/ximi-mojito/android_kernel_xiaomi_mojito/tree/personal) every day, and switches back to `backslashxx/KernelSU` if that repo comes back. backslashxx's last commit from his own repo is kept untouched on the `final` branch.
- Hook style: manual hooks, next to the SUSFS hooks. The base patch `patches/base/0001-aigis-legion-to-xxksu-susfs.patch` puts them into the Aigis tree; `patches/kernelsu/0001-native-wrappers.patch` and `0002-susfs-lifecycle-calls.patch` are applied to xxKSU itself.
- Manager app: the `KernelSU_...apk` of the newest [Najip/xxKSU release](https://github.com/Najip/xxKSU/releases), built from the same `sync-mojito` code.
- Updates: each new Najip/xxKSU release starts a pre-release build of this kernel (both flavors) through the `KERNEL_DISPATCH_TOKEN` secret; the upstream check also watches `sync-mojito`.
- NoMount: built into the kernel, the same way; its module `NoMount-...-builtin-4.14-aigis-xxksu-...zip` travels inside the xxKSU kernel ZIP.
- Why it is here again: the kernel started with xxKSU, moved to BakaSU only on 2026-11-23 and dropped xxKSU when `backslashxx/KernelSU` was taken down. Since backslashxx kept working on it in the mojito tree, it was added back on 2026-11-26. See the README.

## No root

- **Root flavor: No root** builds the Aigis kernel as a plain kernel: no KernelSU, no SUSFS, no NoMount. Kernel `aigis-noroot` in `scripts/sources.conf`.
- How: `patches/base/0001-aigis-legion-to-noroot.patch` takes the KernelSU and NoMount lines out of the kernel's build files and its config. The hooks they used in the kernel code are behind `#ifdef` and are not compiled. Nothing is downloaded for a root manager or SUSFS.
- Checked in every build (`scripts/prepare_sources.sh`, `scripts/build_kernel.sh`): the tree has no KernelSU, NoMount or SUSFS file; the config has none of their options; the finished kernel has none of their symbols. The build fails otherwise.
- The same fixes as the root kernels (network, flashlight, WiFi, IPv4, GPU floor) and the same config additions (`configs/a325x-noroot.config`).
- The ZIP (`A325X-Aigis-NoRoot-<date>-k<kernel commit>....zip`) installs **no root module**: nothing on such a phone could load one. So no companion module, no JPEG + BBR fix module (the JPEG fix and BBR then work only if the ROM has them itself; the ZIP says so), no Valhall drivers module.
- **Valhall GPU** builds need the r32p1 GPU drivers in the ROM (LumiROM 9.0.4 and newer). The ZIP checks the ROM before it writes anything and stops if they are missing. Rename the ZIP to end in `-force.zip` to flash anyway, or build with Valhall GPU unticked.
- Power plans without root: the [companion app](app-control.md), on a kernel built with the test fix `app-control`.
- For now: release type `CI` and commit mode `Latest` only; it is not part of `Both`, of releases or of the upstream check.
