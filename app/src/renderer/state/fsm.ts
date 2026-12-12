// 명시적 reducer 상태 머신 (XState 미사용 — depth_plan.md §7.4 / electron_architecture.md §5)
// 상태머신이 버튼 활성화·엔진 프로세스·partial 정리를 "소유"한다 — 컴포넌트는 아래 selector만 사용한다.

export type EngineState =
  | 'idle'
  | 'probing'
  | 'ready'
  | 'starting-engine'
  | 'warming-model'
  | 'processing'
  | 'finalizing'
  | 'verifying'
  | 'complete'
  | 'cancelled'
  | 'engine-crashed'
  | 'error'

export const ENGINE_STATES: readonly EngineState[] = [
  'idle',
  'probing',
  'ready',
  'starting-engine',
  'warming-model',
  'processing',
  'finalizing',
  'verifying',
  'complete',
  'cancelled',
  'engine-crashed',
  'error'
]

export type FsmEvent =
  | 'SELECT_INPUT'
  | 'PROBE_OK'
  | 'PROBE_FAILED'
  | 'START'
  | 'ENGINE_READY'
  | 'PROGRESS_PROCESSING'
  | 'PROGRESS_FINALIZING'
  | 'PROGRESS_VERIFYING'
  | 'COMPLETE'
  | 'CANCELLED'
  | 'ENGINE_CRASHED'
  | 'ERROR'
  | 'RESET'

export const FSM_EVENTS: readonly FsmEvent[] = [
  'SELECT_INPUT',
  'PROBE_OK',
  'PROBE_FAILED',
  'START',
  'ENGINE_READY',
  'PROGRESS_PROCESSING',
  'PROGRESS_FINALIZING',
  'PROGRESS_VERIFYING',
  'COMPLETE',
  'CANCELLED',
  'ENGINE_CRASHED',
  'ERROR',
  'RESET'
]

/** 상태별 정의된 전이만 유효 — 표에 없는 (state,event) 조합은 무시(동일 상태 유지) */
const STATE_TRANSITIONS: Record<EngineState, Partial<Record<FsmEvent, EngineState>>> = {
  idle: {
    SELECT_INPUT: 'probing'
  },
  probing: {
    PROBE_OK: 'ready',
    PROBE_FAILED: 'error'
  },
  ready: {
    SELECT_INPUT: 'probing',
    START: 'starting-engine'
  },
  // F1: 실제 엔진은 probe 시점에 spawn되어 수명 전체에 1회만 'ready'를 보낸다(스폰이 idempotent라
  // job 시작마다 다시 오지 않음) — probe 단계에서 이미 소비되므로 starting-engine/warming-model은
  // ENGINE_READY를 기다리지 말고 progress/complete 이벤트를 직접 받아 전이해야 실사용에서 멈추지 않는다.
  // ENGINE_READY 전이는 과거 목엔진·향후 재설계 호환을 위해 유지한다(현재 상태에서도 여전히 유효한 전이).
  'starting-engine': {
    ENGINE_READY: 'warming-model',
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete'
  },
  'warming-model': {
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete'
  },
  processing: {
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete'
  },
  finalizing: {
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete'
  },
  verifying: {
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete'
  },
  complete: {
    SELECT_INPUT: 'probing',
    RESET: 'idle'
  },
  cancelled: {
    SELECT_INPUT: 'probing',
    RESET: 'idle'
  },
  'engine-crashed': {
    SELECT_INPUT: 'probing',
    RESET: 'idle'
  },
  error: {
    SELECT_INPUT: 'probing',
    RESET: 'idle'
  }
}

/** 어느 상태에서도 도달 가능한 전이 (depth_plan.md §7.4: "어느 상태에서도 cancelled/engine-crashed/error로 갈 수 있다") */
const GLOBAL_TRANSITIONS: Partial<Record<FsmEvent, EngineState>> = {
  CANCELLED: 'cancelled',
  ENGINE_CRASHED: 'engine-crashed',
  ERROR: 'error'
}

/** 순수 전이 함수 — (state, event) -> state. 정의되지 않은 조합은 원래 state를 그대로 반환(무시). */
export function transition(state: EngineState, event: FsmEvent): EngineState {
  const stateNext = STATE_TRANSITIONS[state]?.[event]
  if (stateNext !== undefined) return stateNext
  const globalNext = GLOBAL_TRANSITIONS[event]
  if (globalNext !== undefined) return globalNext
  return state
}

/** Cancel 버튼 활성화 조건 — 진행 중인 job이 있는 상태에서만.
 *  F7: finalizing/verifying(커밋 지점 이후)은 제외 — 네이티브가 이 구간의 cancel을 무시하고
 *  cancel_after_commit 경고만 보내므로, UI도 같은 시점부터 버튼을 비활성화해 헛클릭을 막는다. */
export function isCancelable(state: EngineState): boolean {
  return state === 'starting-engine' || state === 'warming-model' || state === 'processing'
}

/** Start 버튼 활성화 조건 — 메타데이터 probe까지 끝나 대기 중일 때만 */
export function isStartable(state: EngineState): boolean {
  return state === 'ready'
}

/** job이 진행 중인지(취소 가능 여부와 무관) — finalizing/verifying(커밋 지점 이후, cancel 불가)도 포함한다.
 *  isCancelable보다 넓은 상위 집합: elapsed 타이머 유지, 입력 재선택 차단 등 "job 실행 중" 판단에 쓴다. */
export function isJobActive(state: EngineState): boolean {
  return (
    state === 'starting-engine' ||
    state === 'warming-model' ||
    state === 'processing' ||
    state === 'finalizing' ||
    state === 'verifying'
  )
}

/** 입력 파일 재선택(드래그드롭/찾아보기) 가능 조건 — 진행 중인 job이 없을 때만 */
export function canSelectInput(state: EngineState): boolean {
  return !isJobActive(state) && state !== 'probing'
}
