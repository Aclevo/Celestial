#!/usr/bin/make -f
# Change the default shell /bin/sh which does not implement 'source'
# source is needed to work in a python virtualenv
SHELL := /bin/bash
# Version of the Celestial release. Used for ISO names, labels and release artifacts.
CELESTIAL_VERSION ?= 5.3.0
# Fall back to CELESTIAL_VERSION when the clone does not contain any tags
LAST_TAG := $(shell git describe --tags --abbrev=0 2>/dev/null || echo $(CELESTIAL_VERSION))
# Email of the GPG key used to sign release checksums ('make sign_checksums MAINTAINER_EMAIL=...')
MAINTAINER_EMAIL ?=
LIBVIRT_STORAGE_PATH := /var/lib/libvirt/images/
VM_NAME := celestial-test
ISO_NAME := celestial-$(CELESTIAL_VERSION)-debian-trixie-amd64.iso
# Squashfs asserted by 'make check'/'make check_modes' (override for an already-built image)
SQUASHFS ?= binary/live/filesystem.squashfs
# Package manifest that ships beside the squashfs; override for an out-of-tree image
MANIFEST ?= $(dir $(SQUASHFS))filesystem.packages

# remove 'download_extra' to build without third party software/dotfiles
all: install_buildenv download_extra build

.PHONY: download_extra # download third-party components
download_extra:
	make -f Makefile.extra

.PHONY: install_buildenv # install packages required to build the image
install_buildenv:
	mkdir -p config/packages.chroot/
	sudo apt -y install live-build make build-essential wget git unzip colordiff apt-transport-https rename ovmf rsync python3-venv gnupg
##############################

.PHONY: clean # clear all caches, only required when changing the mirrors/architecture config
clean: clean_kvm
	lb clean --all
	make -f Makefile.extra clean
	rm -rf .venv

build:
	# Build the live system/ISO image (run inside the privileged debian:13.8 container as root)
	lb clean --all
	lb config
	lb build

.PHONY: check_modes # fail if the sealed rootfs lost required setuid/setgid modes
check_modes:
	./scripts/check-special-modes.sh "$(SQUASHFS)"

.PHONY: check_startup # assert the Fast Startup helper, its entries and its SDDM wiring
check_startup:
	./scripts/check-fast-startup.sh

.PHONY: check_recovery # assert the recovery screen, its units, its helpers and its boot entries
check_recovery:
	./scripts/check-recovery-mode.sh

.PHONY: check_restart_options # assert the Restart options menu, helper, policy, entries and packages
check_restart_options:
	./scripts/check-restart-options.sh

.PHONY: check_crash_ui # assert the crash screen, crash report window and their units
check_crash_ui:
	./scripts/check-crash-ui.sh

.PHONY: check_boot_guard # assert the boot guard, safe mode and hardware watchdog
check_boot_guard:
	./scripts/check-boot-guard.sh

.PHONY: check_pre_update_snapshot # assert automatic pre-update snapshots, hook, config and docs
check_pre_update_snapshot:
	./scripts/check-pre-update-snapshot.sh

.PHONY: test_fast_startup # slow: install in QEMU, hibernate, assert the resume (ISO=path/to.iso)
test_fast_startup:
	./scripts/smoke-fast-startup.sh $(ISO)

.PHONY: test_fast_startup_selftest # fast: check the fast-startup harness itself, no ISO needed
test_fast_startup_selftest:
	./scripts/smoke-fast-startup.sh --self-test

.PHONY: test_iso_update # fast: check the ISO update helper against synthetic and real layers
test_iso_update:
	bash tests/test-iso-update.sh

.PHONY: test_crash_preload # fast: check the saved crash initrd cache and its rebuild hooks
test_crash_preload:
	bash tests/test-crash-preload-cache.sh

.PHONY: test_last_good_snapshot # fast: check the GRUB last-good-snapshot entry and picker
test_last_good_snapshot:
	bash tests/test-last-good-snapshot.sh

.PHONY: test_grub_theme # fast: check the Celestial GRUB theme assets, guards and wiring
test_grub_theme:
	bash tests/test-grub-theme.sh

.PHONY: test_plymouth_theme # fast: check the Celestial Plymouth boot screen assets and wiring
test_plymouth_theme:
	bash tests/test-plymouth-theme.sh

.PHONY: test_refresh # fast: check Refresh Celestial helpers and screen flow
test_refresh:
	bash tests/test-refresh.sh

.PHONY: test_celestial_hub # fast: check Celestial Hub helpers, UI logic and packaging
test_celestial_hub:
	bash tests/test-celestial-hub.sh

.PHONY: check # run all ten gates against an existing squashfs (SQUASHFS=...)
check: check_modes check_startup check_recovery check_restart_options check_crash_ui check_boot_guard check_pre_update_snapshot
	./scripts/check-package-manifest.sh "$(SQUASHFS)" "$(MANIFEST)"
	./scripts/check-image-hygiene.sh "$(SQUASHFS)"
	./scripts/check-desktop-entries.sh "$(SQUASHFS)"
	./scripts/check-fast-startup.sh "$(SQUASHFS)"
	./scripts/check-recovery-mode.sh "$(SQUASHFS)"
	./scripts/check-restart-options.sh "$(SQUASHFS)"
	./scripts/check-crash-ui.sh "$(SQUASHFS)"
	./scripts/check-boot-guard.sh "$(SQUASHFS)"
	./scripts/check-pre-update-snapshot.sh "$(SQUASHFS)"

.PHONY: iso # build the ISO, gates and release files in the pinned container
iso:
	./scripts/build-iso.sh

.PHONY: release_assets # split the ISO into GitHub-safe parts with checksums
release_assets:
	./scripts/release-assets.sh

##############################

.PHONY: bump_version # bump all version indicators before a new release
bump_version:
	@echo "Please set version/CELESTIAL_VERSION to $(CELESTIAL_VERSION) in auto/config, config/bootloaders/grub-pc/live-theme/theme.txt, config/bootloaders/isolinux/live.cfg.in, config/bootloaders/isolinux/menu.cfg, doc/md/conf.py and doc/md/download-and-installation.md"

.PHONY: release # generate release files
release: checksums sign_checksums release_archive

# Rename with shell expansion rather than perl-rename, which is not installed
# everywhere (util-linux ships a different `rename`).
.PHONY: checksums # generate checksums of the resulting ISO image
checksums:
	@mkdir -p iso/
	@for f in *.iso; do \
		[ -e "$$f" ] || { echo "checksums: no ISO in $(CURDIR)"; exit 1; }; \
		n=$$(basename "$$f"); \
		n=$${n/live-image/celestial-$(CELESTIAL_VERSION)-debian-trixie}; \
		n=$${n/.hybrid.iso/.iso}; \
		mv -f "$$f" "iso/$$n"; \
	done
	cd iso && sha512sum *.iso > SHA512SUMS

# the signing key must be present and loaded on the build machine
# gpg --export-secret-keys --armor $MAINTAINER_EMAIL > $MAINTAINER_EMAIL.key
# rsync -avzP $MAINTAINER_EMAIL.key $BUILD_HOST:
# ssh -t $BUILD_HOST gpg --import $MAINTAINER_EMAIL.key
.PHONY: sign_checksums # sign checksums with a GPG private key
sign_checksums:
	@test -n "$(MAINTAINER_EMAIL)" || (echo "MAINTAINER_EMAIL is not set. Run 'make sign_checksums MAINTAINER_EMAIL=you@example.org'"; exit 1)
	cd iso; \
	gpg --detach-sign --armor SHA512SUMS; \
	mv SHA512SUMS.asc SHA512SUMS.sign
	# Export the public GPG key used for signing
	gpg --export --armor $(MAINTAINER_EMAIL) > iso/celestial-release.key

.PHONY: release_archive # generate a source code archive
release_archive:
	git archive --format=zip -9 HEAD -o celestial-$(CELESTIAL_VERSION)-$(shell git rev-parse --short HEAD).zip

################################

.PHONY: tests # run all tests
tests: test_imagesize test_kvm_bios test_kvm_uefi

.PHONY: test_imagesize # ensure the image size is less than 2GB
test_imagesize:
	@size=$$(du -b iso/*.iso | cut -f 1); \
	echo "[INFO] ISO image size: $$size bytes"; \
	if [[ "$$size" -gt 2147483648 ]]; then \
		echo '[WARNING] ISO image size is larger than 2GB!'; exit 1; \
	fi

.PHONY: debug_imagesize # generate ISO/squashfs image disk usage report (requires duc)
debug_imagesize:
	sudo mkdir -p /mnt/celestial-iso /mnt/celestial-squashfs
	-sudo mount iso/*.iso /mnt/celestial-iso
	-sudo mount /mnt/celestial-iso/live/filesystem.squashfs /mnt/celestial-squashfs
	sudo duc index /mnt/celestial-squashfs -d celestial-squashfs.duc-index
	sudo duc index /mnt/celestial-iso -d celestial-iso.duc-index
	#duc gui /mnt/celestial-squashfs -d celestial-squashfs.duc-index
	duc gui /mnt/celestial-iso -d celestial-iso.duc-index

.PHONY: clean_kvm # remove files generated by test_kvm_bios/test_kvm_uefi
clean_kvm:
	-virsh destroy $(VM_NAME)
	-virsh undefine $(VM_NAME) --nvram --storage vda

# requirements: iso image must be downloaded from the build machine beforehand
# rsync -avzP $BUILD_HOST:/var/celestial/iso ./
# cp iso/*.iso /var/lib/libvirt/images/
.PHONY: test_kvm_bios # test resulting live image in libvirt VM with legacy BIOS
test_kvm_bios: clean_kvm
	virt-install --name $(VM_NAME) --osinfo debian11 --boot cdrom --video virtio --disk path=$(LIBVIRT_STORAGE_PATH)/$(VM_NAME)-disk0.qcow2,format=qcow2,size=20,device=disk,bus=virtio,cache=none --cdrom "$(LIBVIRT_STORAGE_PATH)$(ISO_NAME)" --memory 3048 --vcpu 2

# UEFI support must be enabled in QEMU config for EFI install tests https://wiki.archlinux.org/index.php/Libvirt#UEFI_Support (/usr/share/OVMF/*.fd)
.PHONY: test_kvm_uefi # test resulting live image in libvirt VM with UEFI
test_kvm_uefi: clean_kvm
	virt-install --name $(VM_NAME) --osinfo debian11 --boot uefi --video virtio --disk path=$(LIBVIRT_STORAGE_PATH)/$(VM_NAME)-disk0.qcow2,format=qcow2,size=20,device=disk,bus=virtio,cache=none --cdrom "$(LIBVIRT_STORAGE_PATH)$(ISO_NAME)" --memory 3048 --vcpu 2

##### DOCUMENTATION #####
# requirements: sudo apt install git jq
#               gitea-cli config defined in ~/.config/gitearc:
# export GITEA_API_TOKEN="AAAbbbCCCdddZZ"
# gitea.issues() {
# 	split_repo "$1"
# 	auth curl --silent --insecure "https://gitea.example.org/api/v1/repos/$REPLY/issues?limit=1000"
# }
.PHONY: update_todo # manual - Update TODO.md by fetching issues from the main gitea instance API
update_todo:
	git clone https://github.com/bashup/gitea-cli gitea-cli
	echo '<!-- This file is automatically generated by "make update_todo" -->' >| doc/md/TODO.md
	echo -e "\n### nodiscc/debian-live-config\n" >> doc/md/TODO.md; \
	./gitea-cli/bin/gitea issues nodiscc/debian-live-config | jq -r '.[] | "- #\(.number) - \(.title) - **`\(.milestone.title // "-")`** `\(.labels | map(.name) | join(","))`"'  | sed 's/ - `null`//' >> doc/md/TODO.md
	rm -rf gitea-cli

.PHONY: doc # run all documentation generation tasks
doc: doc_package_lists doc_md doc_html

.PHONY: doc_md # generate markdown documentation
doc_md: update_todo
	cp README.md doc/md/index.md
	cp CHANGELOG.md doc/md/
	cp LICENSE doc/md/LICENSE.md
	sed -i 's|doc/md/||g' doc/md/*.md

.PHONY: doc_package_lists # generate markdown package list from config/package-lists/
doc_package_lists:
	./doc/gen_package_lists.py

.PHONY: install_dev_docs # install documentation generator (sphinx + markdown + theme)
install_dev_docs:
	python3 -m venv .venv/
	source .venv/bin/activate && pip3 install sphinx myst_parser sphinx_rtd_theme sphinx_external_toc

SPHINXOPTS    ?=
SPHINXBUILD   ?= sphinx-build
SOURCEDIR     = doc/md    # répertoire source (markdown)
BUILDDIR      = doc/html  # répertoire destination (html)
.PHONY: doc_html # manual - HTML documentation generation (sphinx-build --help)
doc_html: install_dev_docs
	source .venv/bin/activate && sphinx-build -c doc/md -b html doc/md doc/html

.PHONY: codespell # manual - run interactive spell checker
codespell:
	python3 -m venv .venv && \
	source .venv/bin/activate && \
    pip3 install codespell && \
	codespell --write-changes --interactive 3 --uri-ignore-words-list '*' \
	--skip '*.venv/*,./.git/*,./doc/md/packages/*'

#####

.PHONY: help # generate list of targets with descriptions
help:
	@grep '^.PHONY: .* #' Makefile | sed 's/\.PHONY: \(.*\) # \(.*\)/\1\t\2/' | expand -t20
