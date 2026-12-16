# Discord post — #project-showcase

Copy the block below into Discord. Attach the screenshots from this folder in this
order: `desktop.png`, `app-launcher.png`, `artcraft-launcher.png`, `dolphin.png`,
`konsole.png`, `boot-menu.png`.

---

**Celestial Linux 5.0.0 — a Debian 13 live desktop built around KDE Plasma 6 and the ArtCraft Craft App Suite**

Celestial is my live-and-installable distro, forked from `debian-live-config` and built with `live-build`. 5.0.0 moves to Debian 13.8 "trixie" and replaces the old XFCE/LightDM session with KDE Plasma 6.3.6 on SDDM — the biggest change the project has had so far.

**What's in the image**
• Plasma 6.3.6 with the Oxygen look-and-feel and the Celestial wallpaper (X11 session by default, Wayland selectable at login)
• Dolphin, Konsole, Kate, Ark, Spectacle, Gwenview
• All 17 ArtCraft Craft apps — PhotoCraft, VectorCraft, FilmCraft, SoundCraft, WordCraft, DeckCraft, PdfCraft, CADCraft… — from ArtCraft's signed APT repo, so LibreOffice, Audacity and pdfchain are gone
• PipeWire audio, zram swap, and a session that runs entirely from RAM: your disks are only ever read

**The build side**
`make iso` builds in a pinned `debian:13.8` container, then four gates check the sealed rootfs: setuid/setgid still on `sudo`/`pkexec`/`fusermount3`, the package manifest matches the image, no APT indices or secrets baked in, desktop entries valid. `SOURCE_DATE_EPOCH` is pinned to the commit date, so the same commit builds a byte-identical ISO. A QEMU harness boots the ISO headless, logs in on the serial console and runs the admin and desktop checks.

**Links**
📥 ISO (4.42 GiB): https://archive.org/download/celestial-5.0.0-amd64/celestial-5.0.0-debian-trixie-amd64.iso
🔑 Checksums: https://github.com/Aclevo/Celestial/releases
💻 Source: https://github.com/Aclevo/Celestial
💬 Discord: https://discord.gg/C6QVUKnJRq

Screenshots: the desktop, app launcher, ArtCraft Launcher, Dolphin, boot time, and the branded boot menu.
