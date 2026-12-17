FROM debian:13.8

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        coreutils \
        isolinux \
        jdupes \
        squashfs-tools \
        util-linux \
        xorriso \
    && rm -rf /var/lib/apt/lists/* \
    && dpkg-query -W -f='${Package}\t${Version}\n' \
        isolinux jdupes squashfs-tools xorriso > /etc/celestial-tool-versions

LABEL org.celestial.tool="celestial builder tools"
