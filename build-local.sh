#!/usr/bin/env bash
# Build ZMK firmware locally in the same container CI uses.
#
#   ./build-local.sh                          # build everything in build/build_say_gay_dongle.yaml
#   ./build-local.sh say_gay                  # use build/build_say_gay.yaml instead
#   ./build-local.sh say_gay_dongle -p        # pristine (clean) build
#   ./build-local.sh say_gay_dongle -u        # re-run `west update` first (after west.yml changes)
#
# Artifacts land in ./firmware/*.uf2
#
# The west workspace lives outside this repo (see WORKSPACE below) because this
# repo is itself a Zephyr module (zephyr/module.yml) and would collide with the
# zephyr/ tree that `west update` clones. This mirrors what
# zmkfirmware/zmk/.github/workflows/build-user-config.yml does with its temp
# base_dir + -DZMK_EXTRA_MODULES.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="${ZMK_WORKSPACE:-$HOME/.cache/zmk-workspace}"
IMAGE="zmkfirmware/zmk-build-arm:stable"

TARGET="say_gay_dongle"
PRISTINE=""
UPDATE=""
for arg in "$@"; do
  case "$arg" in
    -p|--pristine) PRISTINE="1" ;;
    -u|--update)   UPDATE="1" ;;
    -*) echo "unknown flag: $arg" >&2; exit 2 ;;
    *)  TARGET="$arg" ;;
  esac
done

MATRIX="build/build_${TARGET}.yaml"
[ -f "$REPO/$MATRIX" ] || { echo "no such build matrix: $MATRIX" >&2; exit 1; }

mkdir -p "$WORKSPACE" "$REPO/firmware"

# Turn the build matrix into "board<TAB>shield<TAB>cmake-args" lines.
JOBS="$(python3 - "$REPO/$MATRIX" <<'PY'
import sys, yaml
with open(sys.argv[1]) as f:
    doc = yaml.safe_load(f) or {}
for e in doc.get("include", []):
    print("\t".join([
        str(e.get("board", "")),
        str(e.get("shield", "")),
        str(e.get("cmake-args", "")),
    ]))
PY
)"
[ -n "$JOBS" ] || { echo "build matrix produced no jobs" >&2; exit 1; }

# Run everything in one container invocation so west init/update happens once.
docker run --rm -i \
  -u "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -v "$WORKSPACE:/workspace" \
  -v "$REPO:/zmk-config:ro" \
  -v "$REPO/config:/workspace/config:ro" \
  -v "$REPO/firmware:/firmware" \
  -w /workspace \
  "$IMAGE" bash -euo pipefail -s -- "$PRISTINE" "$UPDATE" <<EOF
pristine="\$1"; update="\$2"

if [ ! -d /workspace/.west ]; then
  west init -l /workspace/config
  update=1
fi
if [ -n "\$update" ]; then
  west update --fetch-opt=--filter=tree:0
fi
west zephyr-export

while IFS=\$'\t' read -r board shield cmake_args; do
  [ -n "\$board" ] || continue
  name="\${shield:+\${shield%% *}-}\${board//\//_}"
  echo "::: building \$name"
  west build -s zmk/app -d "/workspace/build/\$name" -b "\$board" \\
    \${pristine:+--pristine=always} -- \\
    -DZMK_CONFIG=/workspace/config \\
    -DZMK_EXTRA_MODULES=/zmk-config \\
    \${shield:+-DSHIELD="\$shield"} \$cmake_args
  cp "/workspace/build/\$name/zephyr/zmk.uf2" "/firmware/\$name.uf2"
done <<'JOBS_EOF'
$JOBS
JOBS_EOF
EOF

echo
echo "firmware written to $REPO/firmware:"
ls -lh "$REPO/firmware"
