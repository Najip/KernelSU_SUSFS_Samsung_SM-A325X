#!/system/bin/sh
# Boot service: puts the chosen power plan and Advanced settings back after a
# reboot (kernel settings do not survive one).
MODDIR=${0%/*}

until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
# The ROM's own performance service sets its values right after boot. Wait
# for it, so the kernel's values saved for "Default" are the real ones and
# the plan is not overwritten a moment later.
sleep 10

sh "$MODDIR/companion.sh" boot

# Start the zygote heap scrubber daemon (no-op if it was turned off, or if the
# binary was not built into this ZIP). Zygote is already up by now.
sh "$MODDIR/companion.sh" scrub boot
