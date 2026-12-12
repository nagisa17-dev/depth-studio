#!/bin/bash
# 네이티브·Electron 통합 테스트용 합성 영상을 생성한다.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$PROJECT_ROOT/fixtures"
GENERATOR="$PROJECT_ROOT/native/DepthEngine/.build/release/fixture-gen"

if [ ! -x "$GENERATOR" ]; then
  echo "먼저 bash scripts/build-native.sh를 실행하세요." >&2
  exit 1
fi

for profile in cfr24 cfr30 cfr60 vfr portrait scenecut; do
  "$GENERATOR" "$profile" "$FIXTURE_DIR"
done
for profile in markers0 markers90 markers180 markers270; do
  "$GENERATOR" "$profile" "$FIXTURE_DIR" --seconds 2
done
"$GENERATOR" cfr30 "$FIXTURE_DIR" --seconds 60 --suffix _60s
