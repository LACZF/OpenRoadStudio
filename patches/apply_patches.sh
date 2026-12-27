#!/bin/sh
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
OHOS_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
ORFS_ROOT=${ORFS_ROOT:-$OHOS_DIR/third_party/OpenROAD-flow-scripts}

apply_one() {
  name="$1"
  dir="$2"
  patch="$3"
  if git -C "$dir" apply --check "$patch" 2>/dev/null; then
    git -C "$dir" apply "$patch" && echo "[patch] applied $name"
    return 0
  fi
  if git -C "$dir" apply --reverse --check "$patch" 2>/dev/null; then
    echo "[patch] already applied $name"
    return 0
  fi
  echo "[patch] FAILED $name in $dir"
  return 1
}

failed=0
apply_one openroad-flow-scripts "$ORFS_ROOT" "$SCRIPT_DIR/openroad-flow-scripts.patch" || failed=1
apply_one openroad "$ORFS_ROOT/tools/OpenROAD" "$SCRIPT_DIR/openroad.patch" || failed=1
apply_one yosys "$ORFS_ROOT/tools/yosys" "$SCRIPT_DIR/yosys.patch" || failed=1

if [ "$failed" -ne 0 ]; then
  tag="patch-fail-$(date +%Y%m%d-%H%M%S)"
  if git -C "$OHOS_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$OHOS_DIR" tag -a "$tag" -m "Patch application failed; adapt patches to updated submodules" || true
    echo "[patch] created adaptation tag $tag in $OHOS_DIR"
  fi
  exit 1
fi
