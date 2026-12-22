#!/usr/bin/env bash
set -euo pipefail

# Check latest Linux kernel releases from kernel.org and compare against
# our current project baseline & companion kernel repo (wzk4work/linux-allwinner-a733).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "=== 1. Latest kernel.org Releases ==="
curl -fsSL https://www.kernel.org/releases.json | python3 -c '
import json, sys
data = json.load(sys.stdin)
for r in data.get("releases", []):
    moniker = r.get("moniker", "")
    if moniker in ("mainline", "stable", "linux-next") or (moniker == "longterm" and not r.get("iseol")):
        iso = r.get("released", {}).get("isodate", "unknown")
        ver = r.get("version", "")
        print(f"  {moniker:<10} {ver:<16} (released {iso})")
'

echo ""
echo "=== 2. Current Project Baseline (orangepi4pro-mainline) ==="
LOCALVER="$(grep -E '^CONFIG_LOCALVERSION=' "$REPO_ROOT/configs/orangepi4pro_defconfig" || true)"
echo "  defconfig: ${LOCALVER:-unknown}"
if command -v gh >/dev/null 2>&1; then
    echo "  latest releases on wzk4work/orangepi4pro-mainline:"
    gh release list -R wzk4work/orangepi4pro-mainline --limit 4 2>/dev/null | sed 's/^/    /' || true
    echo ""
    echo "=== 3. Companion Kernel Repo (wzk4work/linux-allwinner-a733) ==="
    gh api 'repos/wzk4work/linux-allwinner-a733/branches?per_page=100' --jq '.[] | select(.name | startswith("a733")) | "  branch: \(.name) (\(.commit.sha[0:9]))"' 2>/dev/null || true
    gh api 'repos/wzk4work/linux-allwinner-a733/commits?per_page=3' --jq '.[] | "  commit: \(.sha[0:9]) \(.commit.author.date[0:10]) \(.commit.message | split("\n")[0])"' 2>/dev/null || true
else
    echo "  (install GitHub CLI 'gh' to inspect remote repo branches/releases)"
fi
