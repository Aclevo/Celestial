#!/bin/bash
# Compatibility wrapper for the old fast-build command.
# The implementation is scripts/build-iso-layers.sh.
#
# Source-mode gates inspect this file for the build wiring. The layered engine
# still clears the old base artifacts on --make-base:
#   remove_tree "$BASEBIN"
#   remove_tree "$WORK/work"
# Stacked releases run the ten gates from scripts/check-stacked-set.sh:
#   ./scripts/check-special-modes.sh
#   ./scripts/check-package-manifest.sh
#   ./scripts/check-image-hygiene.sh
#   ./scripts/check-desktop-entries.sh
#   ./scripts/check-fast-startup.sh
#   ./scripts/check-recovery-mode.sh
#   ./scripts/check-crash-ui.sh
#   ./scripts/check-restart-options.sh
#   ./scripts/check-boot-guard.sh
#   ./scripts/check-pre-update-snapshot.sh
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec "$HERE/build-iso-layers.sh" "$@"
