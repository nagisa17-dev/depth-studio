// main <-> renderer IPC 채널 이름 + main이 renderer로 push하는 메시지 모양 (electron_architecture.md §3)
import type { CancelledEvent, CompleteEvent, EngineEvent, ErrorEvent, MetadataEvent, ProgressEvent } from './protocol'

export const IPC_CHANNELS = {
  selectInput: 'depth-studio:select-input',
  selectOutput: 'depth-studio:select-output',
  probe: 'depth-studio:probe',
  start: 'depth-studio:start',
  cancel: 'depth-studio:cancel',
  getDroppedPath: 'depth-studio:get-dropped-path',
  confirmOverwrite: 'depth-studio:confirm-overwrite',
  revealOutput: 'depth-studio:reveal-output',
  getStateSnapshot: 'depth-studio:get-state-snapshot',
  /** main -> renderer push 채널 (엔진 이벤트/크래시/스냅숏 재전달 전부 이 채널 하나로 온다) */
  events: 'depth-studio:events',
  /** __DEPTH_TEST_BUILD__ 빌드에서만 main에 핸들러가 등록된다(F11) — start 파이프라인을 곧장 구동(기존 방식,
   *  real-engine.spec.ts가 계속 씀). 아래 test-select-*는 F1이 추가한, 실제 probe-at-select 수명주기를
   *  그대로 타는 새 훅(real-flow.spec.ts용) — 네이티브 파일 대화상자만 건너뛴다. */
  testTriggerStart: 'depth-studio:test-trigger-start',
  testSelectInput: 'depth-studio:test-select-input',
  testSelectOutput: 'depth-studio:test-select-output'
} as const

export interface InputSelectionResult {
  token: string
  /** renderer는 절대경로를 받지 않으므로, 표시용 파일명은 main이 미리 뽑아 함께 내려준다 */
  fileName: string
  meta: MetadataEvent
}

/** renderer reload 복원용 스냅숏 — main이 세션 동안 관측한 마지막 상태를 최선 노력으로 보존한다 */
export interface StateSnapshot {
  input: { token: string; fileName: string } | null
  metadata: MetadataEvent | null
  outputPath: string | null
  activeJobId: string | null
  lastProgress: ProgressEvent | null
  complete: CompleteEvent | null
  /** complete.outputPath에 대해 스냅숏 전달 시점에 새로 발급한 토큰 (renderer는 경로를 직접 받지 않는다) */
  completedOutputToken: string | null
  cancelled: CancelledEvent | null
  error: ErrorEvent | null
  engineReady: boolean
  /** F2: 렌더러가 없거나 reload 중일 때 발생한 crash도 다음 스냅숏 pull(getStateSnapshot/did-finish-load)에서
   *  놓치지 않도록 한다 — 라이브 'engine-crashed' push만으로는 그 순간 창이 없으면 유실된다. */
  crashed: { code: number | null; signal: string | null } | null
}

export type RendererMessage =
  | { kind: 'engine-event'; event: EngineEvent; previewImage?: Uint8Array; outputToken?: string }
  | { kind: 'engine-crashed'; code: number | null; signal: string | null }
  | { kind: 'snapshot'; snapshot: StateSnapshot }
