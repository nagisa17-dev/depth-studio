#!/bin/bash
# 모델 확보·컴파일부터 네이티브 엔진 릴리즈 빌드까지 한 번에 수행하는 스크립트
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

MODEL_SRC="$PROJECT_ROOT/resources/models/DepthAnythingV2SmallF16.mlpackage"
MODEL_DEST="$PROJECT_ROOT/resources/models/DepthAnythingV2SmallF16.mlmodelc"

echo "== 1/3: 모델 파일 확보 =="
bash "$SCRIPT_DIR/fetch-model.sh"

echo "== 2/3: 모델 컴파일 (.mlpackage -> .mlmodelc) =="
should_compile=true
if [ -e "$MODEL_DEST" ]; then
    # mlpackage는 디렉토리라 mtime 비교 기준으로 Manifest.json을 대표값으로 쓴다.
    src_marker="$MODEL_SRC/Manifest.json"
    if [ -e "$src_marker" ] && [ "$MODEL_DEST" -nt "$src_marker" ]; then
        should_compile=false
    fi
fi

if [ "$should_compile" = true ]; then
    swift "$SCRIPT_DIR/compile-model.swift" "$MODEL_SRC" "$MODEL_DEST"
else
    echo "이미 최신 상태, 컴파일 건너뜀: $MODEL_DEST"
fi

echo "== 3/3: 네이티브 엔진 릴리즈 빌드 =="
# F16: -file-prefix-map으로 컴파일러가 소스 경로를 박아 넣는 자리(#file/#filePath 매크로 기본 인자,
# fatalError/precondition 기본 file: 인자, DWARF 디버그 정보 등)에서 로컬 절대경로(/Users/<사용자명>/...)를
# 중립 플레이스홀더로 치환한다 — 배포되는 DepthEngineCLI가 개발자의 사용자명/디렉터리 구조를 노출하지
# 않도록 하는 방어적 강화(Swift 6.3.3에서 동작 실측 확인됨). package-app.sh의 strings 스캔 게이트가
# 실제로 새지 않았는지 확인한다. -Xswiftc를 두 번 써야 한다(플래그와 값이 각각 별개 토큰으로 전달됨).
(cd "$PROJECT_ROOT/native/DepthEngine" && swift build -c release --arch arm64 \
    -Xswiftc -file-prefix-map -Xswiftc "$PROJECT_ROOT=/depth-studio-src")

echo ""
echo "빌드 완료. 산출물:"
echo "  모델(.mlmodelc): $MODEL_DEST"
for exe in DepthEngineCLI fixture-gen output-verify DepthEngineTests; do
    echo "  실행 파일: $PROJECT_ROOT/native/DepthEngine/.build/release/$exe"
done
