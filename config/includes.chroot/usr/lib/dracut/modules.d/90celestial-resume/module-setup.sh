#!/bin/bash
# Celestial installed-system dracut module: carry the per-machine resume
# target into the initramfs so the initrd finds the hibernation image on its
# own, without resume= on the kernel command line.
#
# The helper writes /etc/celestial/resume.conf on the installed system with
# RESUME=UUID=... and (for a swap file on btrfs) RESUME_OFFSET=... . This
# module installs that file and a systemd generator into the initramfs. The
# generator writes the systemd-hibernate-resume.service drop-ins with the
# explicit device and offset, because systemd's own hibernate-resume generator
# only reads resume= from /proc/cmdline, not dracut's embedded /etc/cmdline.d.

check() {
    return 0
}

depends() {
    echo systemd resume
}

install() {
    inst_simple "$moddir/celestial-hibernate-resume-generator" \
        "/usr/lib/systemd/system-generators/celestial-hibernate-resume-generator"
    chmod 0755 "${initdir}/usr/lib/systemd/system-generators/celestial-hibernate-resume-generator"
    # Install the real resume binary under a private name and put the
    # root-stamp check wrapper at the standard path. Every caller of
    # systemd-hibernate-resume then goes through the check, regardless of
    # which generator or drop-in configured the service.
    inst_simple /usr/lib/systemd/systemd-hibernate-resume \
        /usr/lib/celestial/systemd-hibernate-resume.real
    chmod 0755 "${initdir}/usr/lib/celestial/systemd-hibernate-resume.real"
    mkdir -p "${initdir}/usr/lib/systemd"
    cp -f "$moddir/celestial-hibernate-resume" \
        "${initdir}/usr/lib/systemd/systemd-hibernate-resume"
    chmod 0755 "${initdir}/usr/lib/systemd/systemd-hibernate-resume"
    if [ -f /etc/celestial/resume.conf ]; then
        inst_simple /etc/celestial/resume.conf /etc/celestial/resume.conf
    fi
    # Tools the pre-resume root-stamp check needs before sysroot is mounted.
    inst_multiple mount umount btrfs dd tr tail head sort sleep sync rm uname
}
