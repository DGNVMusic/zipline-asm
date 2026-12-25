#!/usr/bin/env bash
# Boots the image on an empty database and uses it: healthcheck, first setup,
# upload and download, a video thumbnail and a clean stop.
#
#   FFMPEG=/path/to/ffmpeg docker-smoke.sh IMAGE DATABASE_URL [docker run options...]
#
# The image has no ffmpeg: FFMPEG names a fully static one on the host, which is
# mounted into it the way the README tells users to.
# The server has to be reachable at 127.0.0.1:$PORT (default 3000), so pass
# -p 127.0.0.1:3000:3000 or --network host. Needs docker and curl.
set -euo pipefail

image=$1
database=$2
shift 2
port=${PORT:-3000}
base=http://127.0.0.1:$port
name=zipline-smoke-$$
work=$(mktemp -d)
mount=type=bind,src=${FFMPEG:?set it to a static ffmpeg},dst=/usr/local/bin/ffmpeg,readonly

cleanup() {
    status=$?
    [ "$status" -eq 0 ] || docker logs "$name" >&2 || true
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker volume rm "$name" >/dev/null 2>&1 || true
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT

fail() {
    echo "smoke: $*" >&2
    exit 1
}

# A new named volume: the unprivileged user has to be able to write to it.
docker run -d --name "$name" -v "$name":/data --mount "$mount" \
    -e CORE_SECRET="$(head -c 48 /dev/urandom | base64 | tr -d '/+=\n')" \
    -e DATABASE_URL="$database" \
    -e CORE_PORT="$port" \
    "$@" "$image" >/dev/null

health=$(curl -sS --retry 30 --retry-delay 1 --retry-all-errors "$base/api/healthcheck")
[ "$health" = '{"pass":true}' ] || fail "healthcheck answered: $health"
echo "healthcheck ok"

login='{"username":"administrator","password":"smoke-test-password"}'
curl -fsS -o /dev/null -H 'content-type: application/json' -d "$login" "$base/api/setup"
curl -fsS -o /dev/null -c "$work/cookies" -H 'content-type: application/json' -d "$login" "$base/api/auth/login"
token=$(curl -fsS -b "$work/cookies" "$base/api/user/token" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "$token" ] || fail "no API token"

# upload FILE TYPE -> the file's /raw/ address
upload() {
    curl -fsS -H "authorization: $token" -F "file=@$1;type=$2" "$base/api/upload" |
        sed -n 's/.*"url":"\([^"]*\)".*/\1/p' | sed 's#/u/#/raw/#'
}

head -c 1000000 /dev/urandom >"$work/test.bin"
url=$(upload "$work/test.bin" application/octet-stream)
[ -n "$url" ] || fail "the upload returned no address"
curl -fsS -o "$work/downloaded.bin" "$url"
cmp "$work/test.bin" "$work/downloaded.bin" || fail "the download differs from the upload"
echo "upload and download ok"

# The mounted ffmpeg makes the clip, inside the image.
docker run --rm --mount "$mount" --entrypoint /usr/local/bin/ffmpeg "$image" -v error \
    -f lavfi -i testsrc=size=320x240:rate=10:duration=2 \
    -movflags frag_keyframe+empty_moov -f mp4 - >"$work/clip.mp4"
[ -n "$(upload "$work/clip.mp4" video/mp4)" ] || fail "the video upload returned no address"
curl -fsS -o /dev/null -H "authorization: $token" -H 'content-type: application/json' \
    -d '{"rerun":false}' "$base/api/server/thumbnails"
for _ in $(seq 60); do
    logs=$(docker logs "$name" 2>&1)
    case $logs in
        *"failed to generate thumbnail"* | *"cannot find ffmpeg"*) fail "no thumbnail" ;;
        *"generated thumbnail"*) break ;;
    esac
    sleep 1
done
case $logs in
    *"generated thumbnail"*) echo "thumbnail ok" ;;
    *) fail "no thumbnail after a minute" ;;
esac

# The server is PID 1, and still has to stop on SIGTERM.
docker stop -t 20 "$name" >/dev/null
code=$(docker inspect -f '{{.State.ExitCode}}' "$name")
[ "$code" = 0 ] || fail "docker stop: exit status $code"
echo "clean stop ok"
