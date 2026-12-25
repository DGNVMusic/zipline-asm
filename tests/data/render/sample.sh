#!/bin/sh
# back up the uploads
set -eu
DEST="${1:-/var/backups}"
for file in ./uploads/*; do
    [ -f "$file" ] || continue
    cp "$file" "$DEST/"   # keep the name
done
echo 'done: $DEST is not expanded here'
count=$#
