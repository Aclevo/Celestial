#!/bin/bash
# Celestial installed-system dracut module: count boots that never reach
# userspace. The helper runs just before switch-root and increments a small
# counter on the @log subvolume. celestial-bootguard mark-good clears it after
# a good boot. The crash screen and recovery read it.
#
# GRUB recordfail is not used: stock GRUB cannot save its environment on a
# btrfs-only disk.

check() {
    return 0
}

depends() {
    echo systemd btrfs
}

install() {
    inst_multiple mount umount cat mkdir rmdir sync
    inst_simple "$moddir/celestial-early-crash" \
        "/usr/local/sbin/celestial-early-crash"
    chmod 0755 "${initdir}/usr/local/sbin/celestial-early-crash"
    inst_simple "$moddir/celestial-early-crash.service" \
        "/usr/lib/systemd/system/celestial-early-crash.service"
    mkdir -p "${initdir}/etc/systemd/system/initrd-switch-root.target.wants"
    ln -sf /usr/lib/systemd/system/celestial-early-crash.service \
        "${initdir}/etc/systemd/system/initrd-switch-root.target.wants/celestial-early-crash.service"
}
