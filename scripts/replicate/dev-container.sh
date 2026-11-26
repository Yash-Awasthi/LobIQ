#!/usr/bin/env bash
# rebuilds: the dev-image cold-build, first-green and size tables (a Docker build on one host).
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
docker\ build\ *) ;;
*) fail "the header command is not a docker build: $cmd" ;;
esac
# The tables are a Docker image build: network to the apt and vcpkg mirrors, the Dockerfile owned by
# another unit, and the host to itself. The doc's own caveat says the seconds were one shared host
# with another project's containers running; this unit was told not to start a second image build.
command -v docker >/dev/null 2>&1 ||
    skip "needs a Docker daemon: the doc's command is docker build + docker run, and this container has no docker CLI"
skip "needs exclusive use of the host for a full docker build (apt mirror + vcpkg clone, several hundred seconds, network); another unit is building an image this hour and this unit must not start a second heavy build. Every table is one shared host's wall clock (the doc's own caveat), so the seconds are not reproducible anywhere else"
