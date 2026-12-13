#!/usr/bin/env bash
# Runs the static analysers, and the dependency and secret checks, and writes their output to
# docs/security/, each in its own file. It fails if a tool fails or reports a problem.
#   bash scripts/security.sh
# Slither's, Wake's and forge lint's findings are listed one to a line, in slither-findings.txt,
# wake-findings.txt and forge-lint-findings.txt, each reviewed in docs/security-report.md. CI runs
# this script and fails if any list changes, so a new finding fails until it's reviewed and the list
# updated. Needs forge, slither with solc 0.8.34, wake, osv-scanner and gitleaks on PATH.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=docs/security
mkdir -p "$OUT" || exit 1
failed=0
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

run() {
  local name=$1
  shift
  echo "== $name"
  {
    echo "\$ $*"
    # Without colour codes, trailing spaces, or this machine's paths.
    "$@" 2>&1 | sed -E -e 's/\x1b\[[0-9;]*m//g; s/[[:space:]]*$//' -e "s#$PWD/##g" -e 's#/home/[^/ ]+#~#g'
    echo "exit status: ${PIPESTATUS[0]}"
  } > "$OUT/$name.txt"
  local status
  status=$(tail -n 1 "$OUT/$name.txt" | sed 's/exit status: //')
  echo "   exit status $status"
  [ "$status" = 0 ] || failed=1
}

# Slither, with every detector, on the Foundry project, with its findings outside the governance's own
# contracts filtered out: forge-std, OpenZeppelin, CCIP's vendored interfaces, the tests and the
# demo. It exits with a failure when it has findings, so whether it finished is read from its JSON.
echo "== slither"
slither . --filter-paths "lib/|test/|script/|src/vendor/" --json "$WORK/slither.json" > "$WORK/slither.log" 2>&1
python3 - "$WORK/slither.json" "$OUT/slither-findings.txt" <<'PY' || { tail -20 "$WORK/slither.log"; failed=1; }
import json, sys
report, out = sys.argv[1:]
data = json.load(open(report))
if not data.get("success"):
    sys.exit(f"Slither didn't finish: {data.get('error')}")
lines = sorted(
    f'{d["check"]} ({d["impact"]}, {d["confidence"]} confidence): {d["description"].splitlines()[0].strip()}'
    for d in data["results"].get("detectors", [])
)
with open(out, "w", encoding="utf-8", newline="\n") as f:
    f.write("Slither 0.11.6's detectors on src/, without src/vendor/, written by scripts/security.sh.\n\n")
    f.write("\n".join(lines) + "\n" if lines else "No findings.\n")
print(f"   {len(lines)} finding(s)")
PY

# Wake's detectors, on a scratch copy of the contracts, so it never scans lib/ or the tests.
echo "== wake"
mkdir -p "$WORK/wake"
mkdir -p "$WORK/wake/lib/openzeppelin-contracts"
cp -r src wake.toml "$WORK/wake/"
cp -r lib/openzeppelin-contracts/contracts "$WORK/wake/lib/openzeppelin-contracts/"
# Wake exits with 3 when it has findings, so its status alone doesn't say whether it crashed.
status=0
(cd "$WORK/wake" && PYTHONWARNINGS=ignore wake detect --export json all < /dev/null > "$WORK/wake.log" 2>&1) || status=$?
if [ "$status" != 0 ] && [ "$status" != 3 ]; then
  echo "Wake failed, with exit status $status:"
  tail -20 "$WORK/wake.log"
  failed=1
else
  python3 - "$WORK/wake/.wake/detections.json" "$OUT/wake-findings.txt" <<'PY' || failed=1
import json, os, sys
detections, out = sys.argv[1:]
# A run with no findings may write no file at all.
found = json.load(open(detections)) if os.path.exists(detections) else []
lines = []
for d in found:
    loc = d["detection"]["location"]
    lines.append(
        f'{d["detector_name"]} ({d["impact"]}, {d["confidence"]} confidence) '
        f'{loc["relative_path"]}:{loc["start_line"]}: {d["detection"]["message"]}'
    )
with open(out, "w", encoding="utf-8", newline="\n") as f:
    f.write("Wake 4.22.2's detectors on src/, without src/vendor/, written by scripts/security.sh.\n\n")
    f.write("\n".join(sorted(lines)) + "\n" if lines else "No findings.\n")
print(f"   {len(lines)} finding(s)")
PY
fi

# Foundry's own linter, with every lint, on the governance's own contracts in src/, not CCIP's vendored
# interfaces. By default it leaves out the informational and gas lints. It exits with success
# whatever it finds. Lints turned off in the code, where they don't apply, are listed too, each
# with its reason beside it in the code.
echo "== forge lint"
forge lint src/GovernanceSender.sol src/GovernanceReceiver.sol src/Action.sol --severity high med low info gas \
  --json > "$WORK/lint.json" 2> "$WORK/lint.log"
status=$?
if [ "$status" != 0 ]; then
  echo "forge lint failed, with exit status $status:"
  tail -20 "$WORK/lint.log"
  failed=1
else
  python3 - "$WORK/lint.json" "$OUT/forge-lint-findings.txt" <<'PY' || failed=1
import json, sys
report, out = sys.argv[1:]
lines = []
for raw in open(report, encoding="utf-8"):
    if not raw.strip():
        continue
    d = json.loads(raw)
    if d.get("$message_type") != "diagnostic":
        continue
    code = (d.get("code") or {}).get("code") or "?"
    spans = d.get("spans") or [{}]
    span = next((s for s in spans if s.get("is_primary")), spans[0])
    lines.append(f'{code} ({d.get("level")}) {span.get("file_name")}:{span.get("line_start")}: {d["message"]}')
import pathlib, re
off = []
for path in sorted(pathlib.Path("src").glob("*.sol")):
    for number, text in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        match = re.search(r"forge-lint: disable-next-line\(([^)]+)\)", text)
        if match:
            off.append(f"{match.group(1)} {path.as_posix()}:{number + 1}")
with open(out, "w", encoding="utf-8", newline="\n") as f:
    f.write("forge lint 1.8.6, with every lint, on src/, without src/vendor/, written by scripts/security.sh.\n\n")
    f.write("\n".join(sorted(lines)) + "\n" if lines else "No findings.\n")
    f.write("\nTurned off in the code, on the line given, with the reason beside it:\n")
    f.write("\n".join(off) + "\n" if off else "None.\n")
print(f"   {len(lines)} finding(s), {len(off)} turned off in the code")
PY
fi

# Known vulnerabilities in what the project is built from: forge-std and OpenZeppelin Contracts,
# git submodules, at the commits they're pinned to. There's no lockfile: OSV-Scanner reads the commits from git's own
# records, which takes --include-git-root, and a clone with its submodules. It looks up this
# project's own commit too, which OSV knows nothing of.
# lib/ is left out of the walk: OpenZeppelin's repository holds the npm lockfile of its own
# development tools, which this project never installs, and the submodules' commits are read from
# this project's git records, not from lib/. docs/security-report.md reviews what the walk finds there.
run osv-scanner osv-scanner scan source --recursive --include-git-root --x-exclude lib .
# Every commit on this branch, then the files as they are now.
run gitleaks-history gitleaks git . --no-banner --redact --log-opts=HEAD
run gitleaks gitleaks dir . --no-banner --redact

if [ "$failed" != 0 ]; then
  echo "At least one tool failed, or reported a problem. See $OUT/."
  exit 1
fi
echo "Every tool finished. Their output is in $OUT/."
