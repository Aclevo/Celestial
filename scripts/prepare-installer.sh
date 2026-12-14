#!/bin/sh
# This script is retired.
#
# The Debian installer (d-i, its udebs, its gtk initrd and its netinst
# payload) is no longer part of Celestial. The installer is Calamares, which
# unpacks the live SquashFS and needs no package pool: see
# scripts/prepare-calamares.sh and config/includes.chroot/etc/calamares/.
#
# The build does not call this file. It stays so an older build log or release
# note that names it still finds an explanation.
echo "prepare-installer: retired; the installer is Calamares (scripts/prepare-calamares.sh)" >&2
exit 0
