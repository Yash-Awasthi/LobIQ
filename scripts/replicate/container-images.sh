#!/usr/bin/env bash
# rebuilds: the dev and slim image sizes and local content digests from one pinned-base build.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
docker\ build*) ;;
*) fail "the header command is not a docker build: $cmd" ;;
esac
# The table is two images of this tree on the doc's engine; the sizes are local content digests,
# which the doc itself says change on another machine that rebuilds the same commit.
command -v docker >/dev/null 2>&1 ||
    skip "needs the Docker CLI and a running daemon: the doc's command is docker build + docker image inspect, and this host has no docker"
[ "$dry" = 1 ] && { say "ready: docker"; exit 0; }
skip "needs the doc's Docker engine to build lobiq-dev and lobiq-slim from ubuntu:24.04@sha256:562111b8...: the sizes are local content digests and the doc records no tolerance"
