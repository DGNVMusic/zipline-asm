# A FROM scratch image: the static server and the CA certificates for outgoing
# TLS. linux/amd64 only (AVX2, AES-NI and PCLMULQDQ needed, as anywhere else).
#
# INSTALL FFMPEG ON THE HOST BEFORE YOU PULL THE IMAGE: there is none inside.
# It has to be a fully static build, mounted at /usr/local/bin/ffmpeg; a
# distribution's ffmpeg package does not run in here. README.md, "Docker image",
# has the commands. Without it, video thumbnails do not work.
#
#   docker build -t zipline-asm .
#   docker run -d -p 3000:3000 -v zipline-data:/data \
#       --mount type=bind,src=/opt/ffmpeg-static/ffmpeg,dst=/usr/local/bin/ffmpeg,readonly \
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
        nasm binutils make ca-certificates \
    && rm -rf /var/lib/apt/lists/*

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

LABEL org.opencontainers.image.description="Install a static ffmpeg on the host BEFORE pulling: the image has none. See \"Docker image\" in the README."

COPY --from=builder /src/build/zipline /zipline
COPY LICENSE /LICENSE
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder --chown=65532:65532 /out/data /data

# ./uploads, ./uploads/.tmp and ./themes are relative to the working directory.
WORKDIR /data
USER 65532:65532
# where the host's static ffmpeg is mounted
ENV FFMPEG_PATH=/usr/local/bin/ffmpeg
EXPOSE 3000
ENTRYPOINT ["/zipline"]
