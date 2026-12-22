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
    if [ -f /etc/celestial/resume.conf ]; then
        inst_simple /etc/celestial/resume.conf /etc/celestial/resume.conf
    fi
}
