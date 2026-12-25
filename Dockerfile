# A FROM scratch image: the static server, a static ffmpeg for video thumbnails
# and the CA certificates for outgoing TLS. linux/amd64 only (AVX2, AES-NI and
# PCLMULQDQ needed, as anywhere else).
#
#   docker build -t zipline-asm .
#   docker run -d -p 3000:3000 -v zipline-data:/data \
#       -e CORE_SECRET=... -e DATABASE_URL=postgresql://... zipline-asm
#
# Files are kept in /data/uploads. The server runs as uid 65532: a directory
# mounted there from the host has to belong to that user. A database that was
# used elsewhere remembers its temporary directory; point the server back with
# CORE_TEMP_DIRECTORY=/data/uploads/.tmp.
#
# There is no shell or curl inside, so check /api/healthcheck from outside.

# ---- build -------------------------------------------------------------------

# Ubuntu 24.04 for its NASM 2.16.01: newer releases need other flags or fail.
FROM ubuntu:24.04 AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        nasm binutils make curl xz-utils ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# John Van Sickle's build (GPLv3) is linked fully statically, which scratch
# needs. A superseded release moves from releases/ to old-releases/.
ARG FFMPEG_VERSION=7.0.2
ARG FFMPEG_SHA256=abda8d77ce8309141f83ab8edf0596834087c52467f6badf376a6a2a4c87cf67
RUN set -eu; \
    archive="ffmpeg-${FFMPEG_VERSION}-amd64-static.tar.xz"; \
    site=https://johnvansickle.com/ffmpeg; \
    curl -fsSL --retry 3 -o "/tmp/$archive" "$site/releases/$archive" \
        || curl -fsSL --retry 3 -o "/tmp/$archive" "$site/old-releases/$archive"; \
    echo "$FFMPEG_SHA256  /tmp/$archive" | sha256sum -c -; \
    mkdir -p /out; \
    tar -xJf "/tmp/$archive" -C /out --strip-components=1 --no-same-owner \
        "ffmpeg-${FFMPEG_VERSION}-amd64-static/ffmpeg"; \
    rm "/tmp/$archive"

WORKDIR /src
COPY Makefile ./
COPY include ./include
COPY src ./src
COPY assets ./assets
RUN make -j"$(nproc)"

# The server makes these itself; they are here so that a new volume gets them
# with an owner that can write.
RUN mkdir -p /out/data/uploads/.tmp

# ---- run ---------------------------------------------------------------------

FROM scratch

COPY --from=builder /src/build/zipline /zipline
COPY --from=builder /out/ffmpeg /usr/local/bin/ffmpeg
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder --chown=65532:65532 /out/data /data

# ./uploads, ./uploads/.tmp and ./themes are relative to the working directory.
WORKDIR /data
USER 65532:65532
ENV FFMPEG_PATH=/usr/local/bin/ffmpeg
EXPOSE 3000
ENTRYPOINT ["/zipline"]
