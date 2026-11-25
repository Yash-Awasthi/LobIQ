#!/usr/bin/env bash
# What the image is made of, and what has been done about it.
#
#   scripts/deps_scan.sh [--check | --write] [--image IMG] [--top N]
#
#   --check   fail on a HIGH/CRITICAL finding that is not allowlisted, on an allowlist row that has
#             expired, and on an allowlist row that no longer matches anything (default)
#   --image   scan a built image through the docker socket instead of this machine's root filesystem
#   --top N   how many findings to print (default 12)
#
# Three surfaces:
#   1. the Python in studio/, which has no third-party packages at all — checked rather than assumed,
#      by requiring every import to be in the interpreter's own stdlib list;
#   2. the OS packages in the image, by trivy. The first scan found 164 HIGH/CRITICAL findings, all of
#      them in linux-libc-dev: kernel headers, which are build-time text. They are allowlisted with the
#      reason and an expiry, because "we looked" and "we forgot" should not look the same in a year;
#   3. any requirements file that appears later, through pip-audit, so the studio cannot quietly grow a
#      dependency without this gate saying so.
#
# The allowlist is scripts/vuln_allowlist.tsv: package, severity, reason, expires (YYYY-MM-DD). An
# expired row fails the check, which is the point — the expiry is the reminder, and a reminder that
# cannot fail is a comment.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--check
image=""
top=12
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --write) mode=--write ;;
    --image) image=${2:?--image needs a name}; shift ;;
    --top) top=${2:?--top needs a number}; shift ;;
    -h | --help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "deps_scan: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
allowlist=scripts/vuln_allowlist.tsv
today=$(date -u +%F)
fail=0

echo "== python: studio/ has to be stdlib-only"
python3 - <<'PY'
import ast, pathlib, sys
stdlib = set(getattr(sys, "stdlib_module_names", ()))
bad = {}
local = {p.stem for p in pathlib.Path("studio").rglob("*.py")}
local.add("studio")
for path in sorted(pathlib.Path("studio").rglob("*.py")):
    tree = ast.parse(path.read_text(encoding="utf-8"), str(path))
    for node in ast.walk(tree):
        names = []
        if isinstance(node, ast.Import):
            names = [a.name for a in node.names]
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            names = [node.module]
        for name in names:
            root = name.split(".")[0]
            # a module that lives next to this one is local, not a dependency
            if root in stdlib or root in local or root in {"studio", "__future__"}:
                continue
            bad.setdefault(f"{path}: {root}", 0)
            bad[f"{path}: {root}"] += 1
if bad:
    for key in sorted(bad):
        print(f"  third-party import: {key}")
    sys.exit(1)
print("  ok: every import is stdlib")
PY
[ $? = 0 ] || fail=1

echo "== python: pip-audit on any requirements file"
if compgen -G "**/requirements*.txt" >/dev/null 2>&1 || [ -f requirements.txt ]; then
    if command -v pip-audit >/dev/null; then
        pip-audit -r "$(ls **/requirements*.txt requirements.txt 2>/dev/null | head -1)" || fail=1
    else
        echo "  a requirements file exists but pip-audit is not installed; this gate cannot pass" >&2
        fail=1
    fi
else
    echo "  no requirements file in the tree"
fi

echo "== image: HIGH and CRITICAL vulnerabilities"
json=$(mktemp)
trap 'rm -f "$json"' EXIT
if ! command -v trivy >/dev/null; then
    echo "  trivy is not installed; install it or run this in the dev container" >&2
    exit 2
fi
if [ -n "$image" ]; then
    scan=(trivy image --quiet --severity HIGH,CRITICAL --scanners vuln --format json -o "$json" "$image")
else
    # Inside a container there is no docker socket, but there is the very filesystem the image is made
    # from, so rootfs is the honest scan for that case.
    # /usr/local and /root are where a hand-installed scanner lives, and a dev container that holds
    # trivy and gitleaks binaries is not the artifact being shipped: the first run of this gate in the
    # dev container reported 38 Go-toolchain findings in /usr/local/bin/trivy itself.
    scan=(trivy rootfs --quiet --severity HIGH,CRITICAL --skip-dirs /usr/local --skip-dirs /root
        --skip-dirs /tmp --format json -o "$json" /)
fi
"${scan[@]}" >/dev/null 2>&1 || { echo "  trivy failed" >&2; exit 2; }

python3 - "$json" "$allowlist" "$today" "$top" <<'PY' || fail=1
import collections, json, sys
path, allowlist, today, top = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
data = json.load(open(path))
found = collections.Counter()
for result in data.get("Results", []):
    for v in result.get("Vulnerabilities", []) or []:
        if v["Severity"] in ("HIGH", "CRITICAL"):
            found[(v["PkgName"], v["Severity"])] += 1
allowed = {}
for line in open(allowlist, encoding="utf-8") if __import__("os").path.exists(allowlist) else []:
    line = line.rstrip("\n")
    if not line or line.startswith("#"):
        continue
    pkg, sev, reason, expires = line.split("\t")
    allowed[(pkg, sev)] = (reason, expires)
bad = 0
for (pkg, sev), n in sorted(found.items(), key=lambda kv: -kv[1]):
    if (pkg, sev) in allowed:
        reason, expires = allowed[(pkg, sev)]
        if expires < today:
            print(f"  expired: {pkg} {sev} ({n}) was allowed until {expires}: {reason}")
            bad = 1
        continue
    print(f"  not allowlisted: {pkg} {sev} ({n})")
    bad = 1
for (pkg, sev), (reason, expires) in sorted(allowed.items()):
    if (pkg, sev) not in found:
        print(f"  stale row: {pkg} {sev} has no findings any more — delete it ({reason})")
        bad = 1
if not found:
    print("  no HIGH or CRITICAL findings")
else:
    print(f"  {sum(found.values())} findings in {len(found)} package/severity pairs, "
          f"{len(allowed)} allowlisted, {len(allowed)} of the allowlist still needed")
    for (pkg, sev), n in sorted(found.items(), key=lambda kv: -kv[1])[:top]:
        print(f"    {pkg:32s} {sev:9s} {n}")
sys.exit(bad)
PY

if [ "$mode" = --write ]; then
    echo "deps_scan: --write does not write the allowlist on purpose: a row needs a reason and an expiry,"
    echo "           and those are a decision, not a measurement. Add the row by hand."
fi
if [ "$fail" != 0 ]; then
    echo "deps_scan: the supply chain has something that nobody has decided about" >&2
    exit 1
fi
echo "deps_scan: every finding is allowlisted and no allowlist row has expired"
