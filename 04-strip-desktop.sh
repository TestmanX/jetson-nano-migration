#!/bin/bash
# Repeat the headless strip on focal.
# The logic is the same as the bionic strip: filter to packages that are
# actually installed, repair the unpacked/broken packages left by the hop,
# then purge the desktop metas. Keeping ONE implementation avoids the drift
# (and the apt prefs bug) that two copies produced before.
exec bash "$(cd "$(dirname "$0")" && pwd)/01-strip-desktop.sh" "$@"
