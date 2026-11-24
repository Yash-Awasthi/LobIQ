#!/usr/bin/env bash
# Two builds of the same tree, at two different paths, must produce the same bytes.
#
#   scripts/reproduce.sh [--check] [--targets "lobiq book_replay"]
#
# Why: "this binary came from this commit" is a claim only if a rebuild from that commit produces the
# same file. The ways it does not are boring and specific — an absolute build path in __FILE__ or in
# debug info, a random linker build id, a timestamp in a version string — and each one is invisible
# until someone compares digests. This script compares them: same source, two build directories, every
# executable in apps/ hashed twice. A difference names the file and both digests.
#
# Cost: two full builds of the tools with debug info (about three minutes on 20 threads). RelWithDebInfo
# rather than Release because that is where a path can leak at all: without -g there is no line table
# to carry __FILE__, and the check would pass without proving anything. CI runs it as its own job; the
# developer who changed a compile or link flag runs it once.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--run
targets=""
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --targets) targets=${2:?--targets needs a list}; shift ;;
    -h | --help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "reproduce: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

# Two directories, different lengths on purpose: a path that leaks into the binary differs between
# "a" and "bbbb" even after a careless prefix map.
a=build/repro-a
b=build/repro-longer-path
for d in "$a" "$b"; do
    rm -rf "$d"
    if ! cmake --preset release -B "$d" \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        -DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" >/tmp/reproduce-configure.log 2>&1; then
        echo "reproduce: configure of $d failed, see /tmp/reproduce-configure.log" >&2
        exit 1
    fi
done

# Build the same set in both trees, one target name at a time so a missing target is named.
[ -n "$targets" ] || targets=$(sed -n 's/^ *add_executable(\([a-z0-9_]*\).*/\1/p' apps/CMakeLists.txt | sort -u | tr '\n' ' ')
echo "reproduce: $(echo $targets | wc -w) targets, two trees"
for d in "$a" "$b"; do
    if ! cmake --build "$d" -j"$(nproc)" --target $targets >/tmp/reproduce-build.log 2>&1; then
        echo "reproduce: build of $d failed, see /tmp/reproduce-build.log" >&2
        exit 1
    fi
done

# Compare every file the build produced in apps/, not just the ones named on the command line: a
# target that writes a second binary is still part of what the image ships.
fail=0
count=0
for f in $(cd "$a/apps" && find . -type f -perm -u+x ! -name "*.cmake" | sort); do
    if [ ! -f "$b/apps/$f" ]; then
        echo "reproduce: $f exists in $a but not in $b" >&2
        fail=1
        continue
    fi
    da=$(sha256sum "$a/apps/$f" | cut -d' ' -f1)
    db=$(sha256sum "$b/apps/$f" | cut -d' ' -f1)
    count=$((count + 1))
    if [ "$da" != "$db" ]; then
        echo "reproduce: $f differs" >&2
        echo "  $a: $da" >&2
        echo "  $b: $db" >&2
        fail=1
    fi
done
if [ "$fail" != 0 ]; then
    # The usual cause, named so the reader does not have to diff binaries: a path that was not mapped.
    echo "reproduce: a path or a build id is leaking into the binaries (see LOBIQ_REPRODUCIBLE in CMakeLists.txt)" >&2
    exit 1
fi
[ "$count" -gt 0 ] || { echo "reproduce: no binaries were produced" >&2; exit 2; }
echo "reproduce: $count binaries, identical from two paths ($a, $b)"
if [ "$mode" = --check ]; then echo "reproduce: reproducible"; fi
exit 0
