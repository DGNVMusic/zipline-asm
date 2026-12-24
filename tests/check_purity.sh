#!/bin/sh
# The binaries must be static, libc-free ELF files, and our system call numbers
# must agree with the kernel's.
set -eu
status=0
fail() { echo "purity: $*" >&2; status=1; }

for bin in "$@"; do
    readelf -h "$bin" | grep -q 'EXEC' || fail "$bin is not a plain executable"
    ! readelf -lW "$bin" | grep -qE 'INTERP|DYNAMIC' || fail "$bin is dynamically linked"
    [ -z "$(nm -u "$bin")" ] || fail "$bin has undefined symbols"
    ! readelf -lW "$bin" | grep -E 'GNU_STACK|LOAD' | grep -q 'RWE' || fail "$bin has a writable and executable segment"
done

header=/usr/include/x86_64-linux-gnu/asm/unistd_64.h
if [ -f "$header" ]; then
    awk '$1 == "%define" && $2 ~ /^SYS_/ { sub(/^SYS_/, "", $2); print $2, $3 }' include/syscalls.inc |
    while read -r name number; do
        grep -qE "^#define __NR_$name $number\$" "$header" || { echo "purity: SYS_$name is not $number" >&2; exit 1; }
    done || status=1
else
    echo "purity: kernel headers not found, syscall numbers not checked"
fi

[ "$status" -eq 0 ] && echo "purity checks passed"
exit "$status"
