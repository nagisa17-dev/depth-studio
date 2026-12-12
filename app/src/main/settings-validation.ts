// JobSettings 병합/검증 — Electron에 의존하지 않는 순수 함수(단위 테스트를 plain Node/Vitest에서 돌리기 위해 분리).
// 최종 검증권은 엔진(IPCServer.handleStart)에 있다 — 여기서는 renderer 버그가 곧장 엔진의 invalid_settings
// 오류로 새지 않도록 조용히 안전한 기본값으로 되돌리는 1차 방어선 역할만 한다.
import { COMPUTE_UNITS_OPTIONS, DEFAULT_JOB_SETTINGS, type ComputeUnits, type JobSettings } from '../shared/protocol'

const VALID_MAX_SIDES = new Set([512, 768, 1024, 0])
const VALID_STYLES = new Set(['gray', 'inferno', 'viridis'])
const VALID_PREVIEW_FPS = new Set([2, 5, 0])

function isFiniteNumber(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value)
}

/** renderer가 보낸 임의의(unknown) 값을 안전한 JobSettings로 병합·정규화한다.
 *  F10: 필드마다 허용된 값 집합/유한성을 검증한다 — 기존에는 computeUnits만 검증하고 나머지는 그대로
 *  통과시켰다(예: smoothing이 NaN이면 Math.min/max도 NaN을 그대로 전파해 "clamp"가 사실상 무력화됨,
 *  maxSide/style/previewFps는 허용 목록 밖 값도 그대로 통과). 검증에 실패한 필드는 조용히
 *  DEFAULT_JOB_SETTINGS 값으로 되돌린다 — 이 함수는 1차 방어선일 뿐 최종 판단은 여전히 엔진(IPCServer)에 있다. */
export function mergeSettings(input: unknown): JobSettings {
  const partial = (typeof input === 'object' && input !== null ? input : {}) as Partial<JobSettings>

  const maxSide =
    isFiniteNumber(partial.maxSide) && VALID_MAX_SIDES.has(partial.maxSide) ? partial.maxSide : DEFAULT_JOB_SETTINGS.maxSide
  const style =
    typeof partial.style === 'string' && VALID_STYLES.has(partial.style)
      ? (partial.style as JobSettings['style'])
      : DEFAULT_JOB_SETTINGS.style
  const previewFps =
    isFiniteNumber(partial.previewFps) && VALID_PREVIEW_FPS.has(partial.previewFps)
      ? partial.previewFps
      : DEFAULT_JOB_SETTINGS.previewFps
  const smoothing = isFiniteNumber(partial.smoothing) ? Math.min(0.95, Math.max(0, partial.smoothing)) : DEFAULT_JOB_SETTINGS.smoothing
  const computeUnits: ComputeUnits = COMPUTE_UNITS_OPTIONS.includes(partial.computeUnits as ComputeUnits)
    ? (partial.computeUnits as ComputeUnits)
    : DEFAULT_JOB_SETTINGS.computeUnits

  return {
    fps: 30, // 출력 FPS는 UI에서 고정 표시(설정 불가) — depth_plan.md §7.2
    maxSide,
    style,
    invert: Boolean(partial.invert),
    smoothing,
    previewFps,
    computeUnits
  }
}
