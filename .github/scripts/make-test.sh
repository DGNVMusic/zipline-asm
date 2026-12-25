#!/usr/bin/env bash
# The CI build job, run inside a throwaway ubuntu:24.04 or debian:trixie
# container: build with no assembler warnings, run `make test`, check that the
# binary is static. NASMFLAGS_OVERRIDE, when set, replaces the Makefile's flags.
#
# The database tests start PostgreSQL and S3 containers, so the container needs
# the host's Docker (its socket and program) and the host's network:
#
#   docker pull postgres:16 && docker pull versity/versitygw:v1.12.0
#   docker run --rm --init --network host -v /var/run/docker.sock:/var/run/docker.sock \
#       -v "$(command -v docker)":/usr/local/bin/docker:ro -v "$PWD":/src -w /src \
#       ubuntu:24.04 bash .github/scripts/make-test.sh
set -euo pipefail

# openssl and cryptography: the TLS tests. linux-libc-dev: without it the purity
# check skips the system call numbers.
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    nasm binutils make curl ca-certificates openssl linux-libc-dev \
    python3 python3-cryptography python3-venv

# Ubuntu 24.04's Pillow 10.2 writes palette TIFFs that it cannot read back, which
# fails tests/media/test_tiff.py. Debian Trixie has 11.1.0.
python3 -m venv /venv
/venv/bin/pip install pillow==11.1.0

flags=()
[ -z "${NASMFLAGS_OVERRIDE:-}" ] || flags=("NASMFLAGS=$NASMFLAGS_OVERRIDE")

nasm -v
# Everything the tests need is assembled here, so the warning check covers it.
make -j"$(nproc)" "${flags[@]}" all build/unit-tests \
    build/cryptool build/dbtool build/nettool build/mediatool 2>&1 | tee /tmp/build.log
if grep 'warning:' /tmp/build.log; then
    echo "::error::the assembler or linker printed warnings"
    exit 1
fi

make test "${flags[@]}" PYTHON=/venv/bin/python 2>&1 | tee /tmp/test.log
# a suite that cannot find Docker or an image passes all the same
if grep 'SKIPPED: need Docker' /tmp/test.log; then
    echo "::error::suites that need Docker were skipped"
    exit 1
fi

linked=$(ldd build/zipline 2>&1 || true)
echo "$linked"
grep -q 'not a dynamic executable' <<<"$linked"
