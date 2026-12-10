# Building

[Back to the README](../README.md)

## Build Kernel

1. Open the repo on GitHub and go to the **Actions** tab.
2. Pick **Build Kernel** on the left, then press **Run workflow**.
3. Choose the options and press the green **Run workflow** button:
   - **Prefer my own PC (self-hosted)**: ticked by default. If the PC is already busy with another build (any branch or workflow), the run checks the average build times and uses a free GitHub runner when that would finish sooner than waiting. Untick to always use a GitHub runner.
   - **Root flavor**: `Both (BakaSU + xxKSU)` by default, or only `BakaSU` or only `xxKSU`, or `No root` (the plain kernel, release type `CI` only; see [Kernel details](kernels.md#no-root)). A full `Release` always builds both root flavors. Each flavor gives its own kernel ZIP, NoMount module and manager APK (the files below with `bakasu` in the name have an `xxksu` twin).
   - **BakaSU branch**: `main` by default. The run stops if Baka-SU/BakaSU has no such branch.
   - **Valhall GPU** and **Compiler**: see [Kernel details](kernels.md).
   - **uname tag**: `-forkby-gh.Najip` by default, added to the end of `uname -r`. Letters, digits, space and `. _ + -` only (no `/`, the release name is also a folder name). Clear it for the kernel's own name. `bpfloader`, `netbpfload` and `netd` still see the fixed fake version, so networking is not affected. A NoMount module must be built with the same tag.
   - **Network fix**: ticked by default. Untick to build without the UDP GSO network fix (by Juan, LumiROM). Allowed with every release type.
   - **Companion module**: ticked by default. The kernel ZIP carries the companion module and installs it (see [Flashing](flashing.md)), and the module is attached as a ZIP of its own too. Untick for a kernel ZIP without it.
   - **Test fixes**: empty by default. Fixes that have not booted on a real phone yet; see [Kernel details](kernels.md). Write a fix name (`app-control`, the kernel control the [companion app](app-control.md) talks to; `kpti`, which hangs at boot), `all` (every test fix except `kpti`), or the commit of this repo that added a fix, as full SHA, short SHA (7 characters or more) or commit link. A commit stands for the fixes it added, but never for `kpti`, which only its own name turns on. Names and commits of fixes that are in every build by now give a note and change nothing. A wrong name or a commit that added no fix stops the run with the list of what is known. Only with release type `CI`. The run name gets `(TEST ...)`, the ZIP name ends in `-test`, the run summary shows the fixes that were picked, and such a run is never promoted or published. Keep a working kernel ZIP ready in recovery before flashing one.
   - **Commit mode**: `Latest` by default. See [Commit modes](commit-modes.md).
   - **Release**: `CI` by default. On the default branch a `CI` build replaces the one rolling pre-release with the fixed tag `canary` (never marked Latest; the companion's **Update > CI** channel installs it without a GitHub login, as in OhMyKeymint-webui-addon and RKP-Mfr-Auto-Match). Test builds and builds of other branches are never published. `Pre-release` publishes a pre-release, `Release` publishes a full release (any commit mode), and `Release from pre-release` turns a pre-release into the full Release without building (any pre-release, Verified or not). See [Commit modes and releases](commit-modes.md).
   - **Pre-release tag**: empty by default. Only for `Release from pre-release`: the tag of the pre-release to publish (for example `build-20261124-120`); empty = the newest pre-release of this branch.
   - **NoMount release**: `latest` by default (the newest NoMount release), or a release tag such as `v2.3.1`. NoMount is built into every root kernel from that release's commit (there is no separate NoMount LKM any more); its module (the `nm` tool, scripts and WebUI) is that release's own ZIP with the `.ko` files taken out, and goes inside the kernel ZIP (folder `nomount/`, installed when you flash). A new NoMount release therefore means a new kernel build.
4. When the run is green, open it and download from **Artifacts**:
   - `A325X-Aigis-BakaSU-SUSFS-....zip`: the flashable kernel ZIP (downloaded as-is, not a ZIP inside a ZIP). It carries the NoMount module.
   - `build-info-aigis-bakasu.txt`: what was built (also inside the ZIP).
   - `NoMount-...-builtin-4.14-aigis-bakasu-....zip`: the same NoMount module as a separate ZIP, to reinstall it from the manager without flashing the kernel again (only on the kernel it was made for: the NoMount driver is inside that kernel). Releases do not attach it (nor the companion module ZIP): it is in the run's artifacts, since every kernel ZIP carries the modules.
   - The xxKSU manager APK (`KernelSU_...apk`) from the newest [Najip/xxKSU release](https://github.com/Najip/xxKSU/releases), when xxKSU is built (`xxksu-manager-info` says which release).
   - The BakaSU manager APK under its own name, for example `BakaSU_v4.2.0-rc3_35284-arm64-v8a-release.apk`, from the BakaSU Build Manager run of the same commit (the **List manager APK** job). `bakasu-manager-info` says which run. Releases attach the same `.apk`.

No Actions secret is needed. The workflows use the built-in `GITHUB_TOKEN`.

Optional, for the companion app: its release signing key as the secrets `APP_KEYSTORE_B64` (the keystore file, base64), `APP_KEYSTORE_PASSWORD`, `APP_KEY_ALIAS` and, if it differs, `APP_KEY_PASSWORD`. Without them the app is built as a test build signed with a throw-away key (`...-testkey.apk`), which Android will not install over a build signed with another key.

## Build the companion app alone

**Build Companion ZIP** also builds the app (job **Companion app (APK)**): the APK is under Artifacts. On a PC: `bash scripts/build_companion_app.sh out/` (see [companion-app/README.md](../companion-app/README.md)).

## Build log too long

`tools/extract_log.py` makes a short version of a failed build log. In the failed job, click the gear icon -> **View raw logs**, save the page (usually `job-logs.txt`), then double-click `extract_log.py` (needs Python 3) and pick the file. It saves `job-logs-important.txt` next to the script: the failing step, the first errors with the lines around them, every warning and error once, and the end of the log. Send that file.

## NoMount built into the kernel

NoMount has two parts: the driver, which redirects the paths, and its module (the `nm` tool, the boot scripts and the WebUI), which tells the driver what to do. The driver is compiled into every root kernel (`CONFIG_NOMOUNT=y`, from [maxsteeel/nomount](https://github.com/maxsteeel/nomount) `kernel/`, added by `scripts/prepare_sources.sh`); there is no `.ko` and no loader any more. Both come from one NoMount release (NoMount makes its releases from its `master` branch): the driver is compiled from the release's commit, and `scripts/build_nomount.sh` downloads that release's module ZIP (built by NoMount's own CI, so nothing of NoMount is compiled here and no Zig is needed), checks it (the SHA-256 that GitHub gives, the version, the tag still pointing at the commit the driver was built from), takes out the `.ko` files and the loader, and stamps it with the kernel ID. So the `nm` tool and the driver are always the same release. The kernel ZIP carries it and installs it when you flash (see [Flashing](flashing.md)).

The NoMount release is chosen once per run (`scripts/resolve_commits.py` with `scripts/nomount_release.py`: the newest release, the tag you gave, or the pinned release with `Verified`) and is in `sources.json` and `build-info.txt`. Commits on NoMount's `master` after its newest release are not used until NoMount releases them. The module has no update check of its own: NoMount is updated together with the kernel.

## Companion module ZIP only

**Build Companion ZIP** (Actions, on the left) makes only `A325X-Aigis-Najip-Companion-<version>.zip`, without building a kernel; it takes a few seconds. Press **Run workflow**, pick the branch under **Use workflow from**, and download the ZIP from **Artifacts** of the run. It is the same file that Build Kernel keeps in its artifacts (releases do not attach it: every kernel ZIP installs the module). Install it from the root manager.

The module itself is developed in its own repo; `scripts/sync_companion.sh` copies it into `anykernel/companion/`, and that copy is what both workflows use.

## Banners

`assets/banner-xda.png` (README, XDA) and `assets/banner-telegram.png` show the SUSFS, BakaSU, xxKSU and NoMount versions (BakaSU and xxKSU from their release tags, NoMount from the module bundled in the kernel ZIP, in the chips; on the XDA banner the chips grow with their text). The Linux version stays as drawn: 4.14 gets no more updates for this phone. They are drawn from templates in `assets/banner/` (the same pictures with the versions left blank), and `assets/banner/versions.json` holds the versions they show now. A full **Release** compares the release's versions with that file: only when one of them changed does it draw the banners again (before the XDA posts are written, so their banner link is new too) and commit them with the README. Same versions: nothing is drawn or committed.

**Update banners** (Actions) does the same by hand, without a kernel build: empty fields take the versions of the newest full Release; **force** draws them even when nothing changed. To look at other versions locally: `python3 scripts/banners.py render --susfs 2.5.0 --bakasu 4.3.0 --xxksu 3.4.0 --nomount 2.4.0 --out /tmp/preview` (needs Pillow).

After redrawing a banner picture itself, make new templates once with `tools/banner/make_templates.py` (its header says how).
