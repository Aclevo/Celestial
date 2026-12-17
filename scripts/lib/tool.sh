#!/bin/bash
# Shared build tools. Source this file from a build script.
#
# The tool image is built once from scripts/build-tool.Containerfile and tagged
# with the file hash. Build steps run one-shot containers from it, so they do
# not run apt over the network for every step. Target package downloads use a
# host cache directory.

_CELESTIAL_TOOL_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
_CELESTIAL_TOOL_REPO=$(cd "$_CELESTIAL_TOOL_LIB_DIR/../.." && pwd)

celestial_apt_cache_dir() {
	local dir=${CELESTIAL_APT_CACHE:-$_CELESTIAL_TOOL_REPO/.build-cache/apt-archives}
	mkdir -p "$dir"
	chmod 0777 "$dir"
	printf '%s\n' "$dir"
}

celestial_tool_image() {
	if [ -n "${CELESTIAL_TOOL_IMAGE:-}" ]; then
		podman image exists "$CELESTIAL_TOOL_IMAGE" ||
			{ echo "celestial_tool_image: no image $CELESTIAL_TOOL_IMAGE" >&2; return 1; }
		printf '%s\n' "$CELESTIAL_TOOL_IMAGE"
		return 0
	fi

	local file=$_CELESTIAL_TOOL_REPO/scripts/build-tool.Containerfile
	[ -f "$file" ] || { echo "celestial_tool_image: no $file" >&2; return 1; }
	local hash tag
	hash=$(sha256sum "$file" | awk '{print substr($1, 1, 12)}')
	tag="localhost/celestial-builder:$hash"

	if ! podman image exists "$tag" >/dev/null 2>&1; then
		local lock=${CELESTIAL_TOOL_LOCK:-$_CELESTIAL_TOOL_REPO/.build-cache/tool-image.lock}
		mkdir -p "$(dirname "$lock")"
		(
			flock 9
			if ! podman image exists "$tag" >/dev/null 2>&1; then
				echo "I: building $tag once" >&2
				podman build \
					--label "org.celestial.toolfile-sha256=$hash" \
					-t "$tag" -f "$file" "$_CELESTIAL_TOOL_REPO/scripts" >&2
			fi
		) 9>"$lock"
	fi
	printf '%s\n' "$tag"
}
