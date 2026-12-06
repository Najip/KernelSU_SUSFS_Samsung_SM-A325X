#!/system/bin/sh
# Runs at the boot that removes the module. Kernel settings are already back
# to normal after that reboot; only the module's saved choices are left.
rm -rf /data/adb/a325x_companion
