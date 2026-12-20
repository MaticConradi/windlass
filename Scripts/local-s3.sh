#!/bin/sh
#
# Starts or stops the local S3 server the integration tests run against: `rclone serve s3`
# on 127.0.0.1:47821, serving a throwaway directory whose top-level folders are buckets.
#
#   Scripts/local-s3.sh start   # (re)seed the buckets and start the server
#   Scripts/local-s3.sh stop
#
# While it runs, the WindlassTests suites tagged `.localS3` exercise real S3 calls; without it
# they're skipped. Keep the port, keys, and fixture contents in step with
# WindlassTests/LocalS3.swift.

set -eu

PORT=47821
ROOT="${TMPDIR:-/tmp}/windlass-local-s3"
DATA="$ROOT/data"
PIDFILE="$ROOT/rclone.pid"
LOG="$ROOT/rclone.log"

stop() {
    if [ -f "$PIDFILE" ]; then
        kill "$(cat "$PIDFILE")" 2>/dev/null || true
        rm -f "$PIDFILE"
    fi
}

case "${1:-start}" in
start)
    command -v rclone >/dev/null || { echo "rclone isn't installed (brew install rclone)" >&2; exit 1; }
    stop
    rm -rf "$DATA"
    # it-alpha and it-beta are scratch buckets: every test works under its own run prefix in
    # them and removes it afterwards. it-fixed holds fixed contents that tests only read.
    mkdir -p "$DATA/it-alpha" "$DATA/it-beta" "$DATA/it-fixed/docs"
    printf 'readme\n' > "$DATA/it-fixed/readme.txt"
    printf 'one\n' > "$DATA/it-fixed/docs/one.md"
    rclone serve s3 --auth-key windlass-test,windlass-test-secret --addr "127.0.0.1:$PORT" \
        --log-file "$LOG" -v "$DATA" &
    echo $! > "$PIDFILE"
    for _ in $(seq 1 50); do
        if nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
            echo "local S3 listening on 127.0.0.1:$PORT (data: $DATA, log: $LOG)"
            exit 0
        fi
        sleep 0.1
    done
    echo "rclone didn't start; see $LOG" >&2
    exit 1
    ;;
stop)
    stop
    echo "local S3 stopped"
    ;;
*)
    echo "usage: $0 start|stop" >&2
    exit 2
    ;;
esac
