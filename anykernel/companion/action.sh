#!/system/bin/sh
# Root manager "Action" button: run one zygote heap scrub pass now. A short
# wait first, so the trace left by the manager launching this very script is
# also cleaned up in the same pass.
MODDIR=${0%/*}

echo "Zygote heap scrub: starting a pass in 2s..."
sleep 2
sh "$MODDIR/companion.sh" scrub once >/dev/null 2>&1
echo "Done. Recent log:"
sh "$MODDIR/companion.sh" scrub log | tail -n 8
