#!/bin/bash
# 네이티브 빌드 -> 네이티브 테스트(100% 통과 게이트) -> Electron 앱 빌드 -> ad-hoc 코드 서명 -> 서명 검증 ->
# 경로 유출과 테스트 훅 검사를 한 번에 수행한다. electron-builder는 출력
# 디렉터리를 매번 덮어쓰고, codesign은 --force로 재서명하므로 중간에 실패해도 처음부터 다시 돌리면 안전하게
# 완료된다.
#
# 사용법:
#   bash scripts/package-app.sh                      # 기본(prod) 패키지 — __TEST__ 훅 없음. 배포용.
#   PACKAGE_TEST_BUILD=1 bash scripts/package-app.sh  # 테스트 훅 포함 패키지 — release-test/에 만든다.
#                                                        packaged.spec.ts 전용, 배포하지 않는다(F11).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$PROJECT_ROOT/app"
NATIVE_RELEASE_DIR="$PROJECT_ROOT/native/DepthEngine/.build/release"

# F11: __TEST__ 훅(testTriggerStart/testSelectInput/testSelectOutput/window.__DEPTH_STUDIO_TEST__)이
# 예전에는 런타임 env var(DEPTH_TEST=1) 하나로만 켜졌다 — 즉 "배포용으로 빌드된 바로 그 바이너리"에도 훅
# 코드가 물리적으로 들어있었다. __DEPTH_TEST_BUILD__는 빌드 시점 상수(electron.vite.config.ts define)라
# 기본 빌드에서는 false로 치환되고 그 분기가 번들에서 실제로 제거된다 — 테스트 빌드가 필요할 때만 명시적으로
# DEPTH_TEST_BUILD=1로 빌드해 별도 출력 디렉터리(release-test/)에 담는다. 기본 출력(release/)에는 절대
# 섞이지 않는다.
TEST_BUILD="${PACKAGE_TEST_BUILD:-0}"
if [ "$TEST_BUILD" = "1" ]; then
  OUTPUT_DIR_NAME="release-test"
  echo "== 테스트 빌드 모드(PACKAGE_TEST_BUILD=1) — 출력: app/$OUTPUT_DIR_NAME (배포하지 않음, packaged.spec.ts 전용) =="
else
  OUTPUT_DIR_NAME="release"
fi
OUTPUT_DIR="$APP_DIR/$OUTPUT_DIR_NAME"

echo "================================================================"
echo "1/8 -- 네이티브 엔진 릴리즈 빌드"
echo "================================================================"
bash "$SCRIPT_DIR/build-native.sh"

echo ""
echo "================================================================"
echo "2/8 -- 네이티브 테스트 러너 (swift test 불가 -- LESSONS_LEARNED L-004,"
echo "        컴파일된 실행 파일을 직접 돌려 검증한다)"
echo "================================================================"
bash "$SCRIPT_DIR/generate-fixtures.sh"
TEST_OUTPUT="$("$NATIVE_RELEASE_DIR/DepthEngineTests" 2>&1)" || {
  echo "$TEST_OUTPUT"
  echo "오류: 네이티브 테스트 러너가 비정상 종료했습니다." >&2
  exit 1
}
echo "$TEST_OUTPUT" | tail -5

# "총 N개 중 N개 통과, 0개 실패" 형태에서 세 숫자를 뽑아 total==passed && failed==0을 확인한다
# (현재 100/100이지만 스위트가 자라도 계속 맞도록 숫자를 하드코딩하지 않는다).
SUMMARY_LINE="$(echo "$TEST_OUTPUT" | grep -E '총 [0-9]+개 중 [0-9]+개 통과' || true)"
if [ -z "$SUMMARY_LINE" ]; then
  echo "오류: 테스트 요약 줄을 찾을 수 없습니다 -- 출력 형식이 바뀌었을 수 있습니다." >&2
  exit 1
fi
TOTAL="$(echo "$SUMMARY_LINE" | grep -oE '총 [0-9]+' | grep -oE '[0-9]+')"
PASSED="$(echo "$SUMMARY_LINE" | grep -oE '중 [0-9]+개 통과' | grep -oE '[0-9]+')"
FAILED="$(echo "$SUMMARY_LINE" | grep -oE '[0-9]+개 실패' | grep -oE '[0-9]+')"
if [ "$TOTAL" != "$PASSED" ] || [ "$FAILED" != "0" ]; then
  echo "오류: 네이티브 테스트 실패 -- ${TOTAL}개 중 ${PASSED}개 통과, ${FAILED}개 실패" >&2
  exit 1
fi
echo "네이티브 테스트 게이트 통과: ${PASSED}/${TOTAL}"

echo ""
echo "================================================================"
echo "3/8 -- Electron 앱 빌드 (npm ci && npm run build && electron-builder)"
echo "================================================================"
cd "$APP_DIR"
npm ci
if [ "$TEST_BUILD" = "1" ]; then
  DEPTH_TEST_BUILD=1 npm run build
else
  npm run build
fi
npx electron-builder --mac dmg dir --arm64 "-c.directories.output=$OUTPUT_DIR_NAME"

echo ""
echo "================================================================"
echo "4/8 -- 코드 서명 (ad-hoc, 안쪽(엔진)부터 바깥쪽(.app) 순서)"
echo "================================================================"
APP_BUNDLE="$(find "$OUTPUT_DIR" -maxdepth 2 -name '*.app' -print -quit)"
if [ -z "$APP_BUNDLE" ]; then
  echo "오류: .app 번들을 찾을 수 없습니다: $OUTPUT_DIR" >&2
  exit 1
fi
echo ".app 번들: $APP_BUNDLE"

ENGINE_IN_BUNDLE="$APP_BUNDLE/Contents/Resources/engine/depth-engine"
if [ ! -x "$ENGINE_IN_BUNDLE" ]; then
  echo "오류: 번들 안 엔진 실행 파일이 없거나 실행 비트가 없습니다: $ENGINE_IN_BUNDLE" >&2
  exit 1
fi
echo "  -- 중첩 엔진 실행 파일 서명: $ENGINE_IN_BUNDLE"
codesign --force -s - "$ENGINE_IN_BUNDLE"

# --deep는 이 머신에서의 ad-hoc 로컬 전용 빌드에 한해 허용한다(공식 배포/Developer ID 서명에서는 중첩
# 바이너리를 개별적으로 명시 서명하는 편이 권장되지만, 로컬 ad-hoc 용도에서는 --deep로 충분하고 단순하다).
echo "  -- 외곽 .app 서명 (--deep, ad-hoc 로컬 전용)"
codesign --force --deep -s - "$APP_BUNDLE"

echo ""
echo "================================================================"
echo "5/8 -- 서명 검증"
echo "================================================================"
codesign --verify --deep --strict "$APP_BUNDLE"
echo "서명 검증 통과."

echo ""
echo "================================================================"
echo "6/8 -- .dmg 재생성 (서명된 .app 기준)"
echo "================================================================"
# electron-builder는 코드 서명보다 "먼저" .dmg를 만든다(identity: null이라 자체 서명은 건너뛰지만, dmg
# 빌드 자체는 pack 직후 진행됨) — 그래서 위에서 서명한 dir 타겟(.app)과 electron-builder가 만든 .dmg 안의
# .app이 서로 다르다(실측: diff -rq로 다수의 서명 관련 차이 확인). .dmg를 서명된 .app 기준으로 다시 만든다.
DMG_FILE="$(find "$OUTPUT_DIR" -maxdepth 1 -name '*.dmg' -print -quit)"
if [ -z "$DMG_FILE" ]; then
  echo "오류: .dmg 파일을 찾을 수 없습니다." >&2
  exit 1
fi
rm -f "$DMG_FILE" "${DMG_FILE}.blockmap"
DMG_STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$DMG_STAGING_DIR"' EXIT
cp -R "$APP_BUNDLE" "$DMG_STAGING_DIR/"
ln -s /Applications "$DMG_STAGING_DIR/Applications"
hdiutil create -volname "$(basename "$APP_BUNDLE" .app)" -srcfolder "$DMG_STAGING_DIR" -ov -format UDZO "$DMG_FILE"
rm -rf "$DMG_STAGING_DIR"
trap - EXIT
echo "재생성됨: $DMG_FILE (서명된 .app 기준 — 배경 이미지/아이콘 배치는 electron-builder 산출물 대신 기본 Finder 레이아웃)"

echo ""
echo "================================================================"
echo "7/8 -- 경로 유출(F16) / 테스트 훅 부재(F11) 게이트"
echo "================================================================"
# F16: 번들 안 네이티브 엔진 실행 파일에 이 머신의 로컬 절대경로(개발자 사용자명/디렉터리 구조)가 strings로
# 찾아지는지 스캔한다 — build-native.sh가 -file-prefix-map으로 이미 걷어냈어야 한다. 테스트 빌드 여부와
# 무관하게 항상 실행한다(네이티브 바이너리는 JS 테스트 훅과 무관한 별개 산출물이므로 두 빌드 모드 모두에서
# 깨끗해야 한다).
LEAKED_PATH_COUNT="$(strings "$ENGINE_IN_BUNDLE" | grep -Fc "$PROJECT_ROOT" || true)"
if [ "$LEAKED_PATH_COUNT" != "0" ]; then
  echo "오류: 번들 엔진 실행 파일에서 로컬 경로가 ${LEAKED_PATH_COUNT}건 발견되었습니다(F16 회귀): $ENGINE_IN_BUNDLE" >&2
  echo "  -file-prefix-map이 적용됐는지, 캐시가 stale하지 않은지 확인하세요(native/DepthEngine/.build 정리 후 재시도)." >&2
  exit 1
fi
echo "경로 유출 게이트 통과 — 번들 엔진 실행 파일에 로컬 경로 없음 (F16)."

if [ "$TEST_BUILD" = "1" ]; then
  echo "테스트 빌드 모드 — 테스트 훅 부재 게이트는 건너뜁니다(이 빌드는 훅이 있는 게 정상입니다)."
else
  # F11: prod 빌드의 압축된 앱 리소스(app.asar)에 테스트 훅 관련 식별자가 물리적으로 전혀 없는지 확인한다.
  # asar는 그냥 파일들을 이어붙인 아카이브라 strings/grep이 압축 해제 없이도 텍스트 내용을 그대로 찾아낸다.
  ASAR_FILE="$APP_BUNDLE/Contents/Resources/app.asar"
  if [ ! -f "$ASAR_FILE" ]; then
    echo "오류: app.asar를 찾을 수 없습니다: $ASAR_FILE" >&2
    exit 1
  fi
  HOOK_MARKERS=(
    "testTriggerStart"
    "testSelectInput"
    "testSelectOutput"
    "__DEPTH_STUDIO_TEST__"
    "depth-studio:test-trigger-start"
    "depth-studio:test-select-input"
    "depth-studio:test-select-output"
  )
  HOOK_FOUND=0
  for marker in "${HOOK_MARKERS[@]}"; do
    if strings "$ASAR_FILE" | grep -F "$marker" >/dev/null; then
      echo "오류: prod 번들에서 테스트 훅 식별자 발견(F11 회귀): '$marker' in $ASAR_FILE" >&2
      HOOK_FOUND=1
    fi
  done
  if [ "$HOOK_FOUND" != "0" ]; then
    echo "  __DEPTH_TEST_BUILD__ define이 electron.vite.config.ts의 3개 빌드 타깃 모두에 걸려 있는지, prod" >&2
    echo "  빌드가 정말 DEPTH_TEST_BUILD env var 없이 수행됐는지 확인하세요." >&2
    exit 1
  fi
  echo "테스트 훅 부재 게이트 통과 — app.asar에 테스트 훅 식별자 없음 (F11)."
fi

echo ""
echo "================================================================"
echo "8/8 -- 산출물"
echo "================================================================"
APP_SIZE="$(du -sh "$APP_BUNDLE" | cut -f1)"
echo ".app: $APP_BUNDLE ($APP_SIZE)"
if [ -f "$DMG_FILE" ]; then
  DMG_SIZE="$(du -sh "$DMG_FILE" | cut -f1)"
  echo ".dmg: $DMG_FILE ($DMG_SIZE)"
else
  echo "경고: .dmg 파일을 찾을 수 없습니다." >&2
fi

echo ""
echo "패키징 완료."
if [ "$TEST_BUILD" = "1" ]; then
  echo "PACKAGED_APP_PATH=\"$APP_BUNDLE\" 로 packaged.spec.ts E2E를 실행할 수 있습니다."
else
  echo "이 빌드는 테스트 훅이 없는 배포용 prod 빌드입니다. packaged.spec.ts를 돌리려면"
  echo "PACKAGE_TEST_BUILD=1 bash scripts/package-app.sh 로 별도 테스트 빌드를 만드세요."
fi
