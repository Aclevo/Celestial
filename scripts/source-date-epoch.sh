#!/bin/sh
# Print the timestamp a Celestial build must stamp into its artifacts.
#
# live-build exports SOURCE_DATE_EPOCH, but defaults it to the time the build
# started (functions/configuration.sh: `SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-
# $(date '+%s')}"`), which makes every build stamp different timestamps into the
# ISO volume date, the squashfs and the generated files - so every build has a
# different checksum. auto/config and auto/build call this to pin the epoch to
# the source instead:
#
#   1. $SOURCE_DATE_EPOCH, when the caller set one (live-build's own override),
#   2. the commit date of HEAD, so one commit always builds to the same image,
#   3. config/source-date-epoch, for an unpacked source archive without git.
#
# Setting it also switches live-build into its reproducible mode, which uses UTC
# for every date it generates.
set -e

if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
	printf '%s\n' "$SOURCE_DATE_EPOCH"
	exit 0
fi

epoch=$(git log -1 --format=%ct 2>/dev/null || true)
if [ -n "$epoch" ]; then
	printf '%s\n' "$epoch"
	exit 0
fi

epoch=$(cat "$(dirname "$0")/../config/source-date-epoch" 2>/dev/null || true)
if [ -z "$epoch" ]; then
	echo "source-date-epoch: no git commit date and no config/source-date-epoch" >&2
	exit 1
fi
printf '%s\n' "$epoch"
