# Upstream check

[Back to the README](../README.md)

The **Upstream check** workflow runs three times a day (07:00, 15:00 and 23:00 Jakarta time) and looks for new commits in:

- the Aigis kernel (`kernel-4.14-bpf5.15-legion`)
- the Aigis AnyKernel folder (`kernel-ci`, only commits that changed `AnyKernel/`), which the kernel ZIP is packed with
- BakaSU (`main`)
- xxKSU ([Najip/xxKSU](https://github.com/Najip/xxKSU) `sync-mojito`, which follows backslashxx's mojito updates). New xxKSU releases also start a pre-release build right away from Najip/xxKSU itself (secret `KERNEL_DISPATCH_TOKEN`), so this check is the backup.
- Jack's SUSFS (`mainline`), only commits that changed the 4.14 patch the build uses
- NoMount (`master` only; the `dev` branch is not watched)


**Every branch is checked on its own.** Each branch of this repo that has `scripts/sources.conf` and `scripts/upstream_check.py` is checked with its own copy of them, so a branch follows the sources it is set up for (for example another Aigis branch), and its builds run on that branch. Pre-releases of other branches than `main` are tagged `<branch>-YYYYMMDD-N` (slashes as dashes) with their own "what's new", so they stay apart from `main`'s `build-YYYYMMDD-N` ones. New branches are picked up by themselves, nothing to set up.

The newest commits each branch has seen are saved on the default branch, with a short history of what changed: `configs/upstream-state.json` for `main`, and `configs/upstream-state/<branch>.json` (slashes as dashes) for the others. A new branch starts from the commits `main` has seen, so what it is set up to build differently (a new kernel branch, say) is built at its first check; when it builds the same as `main`, it only starts to build at the next upstream update. The state of a deleted branch is removed by the next check. The first check only saves them, and so does the first check after a new source is added to the list. When a later check finds a new commit, it starts one **Build Kernel** run with commit mode `Latest`, NoMount branch `master` and release type **Pre-release**, so every upstream update is published as a pre-release with all files (kernel ZIPs, NoMount modules, BakaSU and xxKSU manager APKs). The new commits are listed in the run summary.

What gets built:

| New commit in | Result |
|---|---|
| Aigis kernel or AnyKernel, BakaSU, xxKSU or SUSFS patch | kernel and NoMount module built (for the flavor that changed, both for the kernel and SUSFS) |
| NoMount only | kernel ZIP kept from the earlier automatic run, NoMount module built from the saved kernel kit (no kernel compile) |

The check passes this to Build Kernel in its `reuse` box. In manual runs leave it empty for a normal build, or paste a run link (or just its number) to keep that run's kernel ZIP. Its NoMount module is kept too when it has one from the chosen **NoMount branch**; otherwise a new one is built from its kernel kit. `nomount <run link>` always builds a new NoMount module. It needs commit mode `Latest` and NoMount `lkm`; release type `CI`, `Pre-release` or `Release` (a full Release of that tested run, Verified not needed). A kept kernel comes from the last automatic run, or from the run that last built it; if that run failed or its files have expired (30 days), the kernel is built instead. Each kept kernel's `build-info.txt` names the run its ZIP was taken from. The run summary of the check has a **File / Built in run** table that marks each file as a new build or reused. The started run is checked by its title; the check fails if it is not the planned one.

Manual **Build Kernel** runs use NoMount branch `master` by default. Run the check by hand from the Actions tab (on `main`) to check every branch now; untick **Build** to only check and save. Started by hand on another branch, it is a **dry run**: every branch is checked and shown in the summary, but nothing is built or saved, unless **Real run** is ticked (to try a changed check on a test branch before merging it). **Only branch** checks just the branch typed there; the others are left as they are. To leave branches out, set the repo variable `UPSTREAM_SKIP_BRANCHES` to space-separated names or globs (for example `wip/* old-*`); their saved state is kept. The old `UPSTREAM_BUILD_REF` variable is no longer used.

For the Aigis kernel, a new commit only counts when it changes the kernel itself. Commits that only touch the tree's own root module (BakaSU, formerly named ReSukiSU, or KSUN or any other KernelSU fork, as a submodule or folder), NoMount, `.gitmodules`, `.github/` or docs (`docs/`, README, `*.md`) are ignored: they do not start a build, since the build uses its own BakaSU and upstream NoMount anyway. They are still saved and listed under **Ignored commits** in the run summary. For NoMount, commits that only touch `.github/` or docs are ignored the same way. Any other file (sources, defconfig, build scripts, SUSFS) counts.
