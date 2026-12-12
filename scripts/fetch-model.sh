#!/bin/bash
# Depth Anything V2 Small Core ML 모델 3개 파일을 Hugging Face에서 내려받고 SHA-256을 manifest로 검증한다
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MODELS_DIR="$PROJECT_ROOT/resources/models"
MANIFEST="$MODELS_DIR/model-manifest.json"
BASE_URL="https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/main"

if [ ! -f "$MANIFEST" ]; then
    echo "오류: manifest 파일이 없음: $MANIFEST" >&2
    exit 1
fi

# manifest의 files 키(= mlpackage 내부 상대경로이자 HF 리포 내 상대경로)를 한 줄씩 읽는다.
FILE_LIST="$(python3 -c '
import json
import sys
with open(sys.argv[1]) as f:
    manifest = json.load(f)
for rel_path in manifest["files"]:
    print(rel_path)
' "$MANIFEST")"

while IFS= read -r rel_path; do
    [ -z "$rel_path" ] && continue
    dest="$MODELS_DIR/$rel_path"

    if [ -f "$dest" ]; then
        echo "이미 존재함, 다운로드 건너뜀: $rel_path"
        continue
    fi

    echo "다운로드 중: $rel_path"
    mkdir -p "$(dirname "$dest")"
    url="$BASE_URL/$rel_path"

    if ! curl -fL --retry 3 --retry-delay 2 -o "$dest" "$url"; then
        echo "오류: 다운로드 실패: $rel_path ($url)" >&2
        rm -f "$dest"
        exit 1
    fi
done <<< "$FILE_LIST"

echo "SHA-256 검증 중..."
python3 -c "
import hashlib
import json
import sys

with open(sys.argv[1]) as f:
    manifest = json.load(f)

models_dir = sys.argv[2]
failed = False

for rel_path, expected_hash in manifest['files'].items():
    full_path = models_dir + '/' + rel_path
    try:
        with open(full_path, 'rb') as fh:
            actual_hash = hashlib.sha256(fh.read()).hexdigest()
    except FileNotFoundError:
        print(f'오류: 파일 없음: {full_path}', file=sys.stderr)
        failed = True
        continue
    if actual_hash != expected_hash:
        print(f'오류: SHA-256 불일치: {rel_path}', file=sys.stderr)
        print(f'  기대값: {expected_hash}', file=sys.stderr)
        print(f'  실제값: {actual_hash}', file=sys.stderr)
        failed = True
    else:
        print(f'확인됨: {rel_path}')

sys.exit(1 if failed else 0)
" "$MANIFEST" "$MODELS_DIR"

echo "모델 파일 다운로드·검증 완료."
