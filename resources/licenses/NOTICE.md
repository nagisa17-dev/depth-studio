# NOTICE — 번들 모델 출처·라이선스

## Depth Anything V2 Small (Core ML, F16)

- 파일: `DepthAnythingV2SmallF16.mlpackage` → 빌드 시 `.mlmodelc`로 컴파일해 번들
- 배포처: Apple — https://huggingface.co/apple/coreml-depth-anything-v2-small (모델 카드 `license: apache-2.0`, 2026-07-19 확인)
- 원 모델: Depth Anything V2 (Small) — https://github.com/DepthAnything/Depth-Anything-V2 (Small 체크포인트 Apache-2.0; Base/Large는 CC-BY-NC-4.0이므로 이 앱은 번들하지 않음)
- 논문: Yang et al., "Depth Anything V2" (arXiv:2406.09414)
- 무결성: `resources/models/model-manifest.json`의 소스 `.mlpackage` 파일별 SHA-256으로 검증

이 앱은 위 모델을 수정 없이 포맷 변환된 형태(Apple 배포 Core ML 패키지)로 포함한다. 전체 라이선스 본문은 `LICENSE-Apache-2.0.txt` 참조.
