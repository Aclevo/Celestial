#!/bin/sh
# Run by Calamares on the live system after umount, only when every install
# step finished without an error. Calamares exits with status 0 when the user
# cancels, so the recovery screen checks this marker to tell a cancel from a
# finished install.
set -eu
mkdir -p /run/celestial-recovery
date -u '+%Y-%m-%dT%H:%M:%SZ' > /run/celestial-recovery/install-complete
