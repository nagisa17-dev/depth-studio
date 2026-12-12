// 앱 전역 reducer — 순수 FSM(fsm.ts)을 감싸 메타데이터/진행률/로그/설정 등 UI 필드를 함께 관리한다.
import { DEFAULT_JOB_SETTINGS, type EngineEvent, type JobSettings, type MetadataEvent, type ProgressEvent } from '../../shared/protocol'
import type { StateSnapshot } from '../../shared/messages'
import { transition, type EngineState } from './fsm'
import { phaseToFsmEvent } from './phase'

export interface LogLine {
  id: number
  level: 'info' | 'warning' | 'error'
  message: string
  timestamp: number
}

/** complete 이벤트에서만 오는 최종 집계 — ProgressEvent의 completed/total은 "고유 추론" 진행률이고
 *  outputFrames(중복 프레임 포함 실제 출력 프레임 수)는 완료 시점에만 알 수 있다(엔진 와이어 프로토콜 한계). */
export interface CompletedStats {
  uniqueFramesInferred: number
  outputFrames: number
  elapsedSeconds: number
}

export interface AppState {
  engineState: EngineState
  /** F9: selectInput()/getDroppedPath() IPC가 아직 왕복 중인지 — probe round-trip이 끝나기 전까지는
   *  engineState 자체가 바뀌지 않으므로(비동기 호출이 끝나야 input-selected/probe-failed가 디스패치됨),
   *  이 플래그가 없으면 사용자가 빠르게 두 번 눌러 겹치는 probe 요청을 만들 수 있다(서버 쪽은 requestId로
   *  매칭해 정합성은 지키지만, 애초에 겹치지 않게 버튼을 잠그는 게 더 낫다). */
  selecting: boolean
  input: { token: string; fileName: string } | null
  metadata: MetadataEvent | null
  outputPath: string | null
  settings: JobSettings
  jobId: string | null
  progress: ProgressEvent | null
  /** 최신 preview JPEG 바이트 — capacity-1(최신 한 장만 유지), object URL 생성은 컴포넌트의 책임(부수효과) */
  previewImage: Uint8Array | null
  completedOutput: { token: string } | null
  completedStats: CompletedStats | null
  /** job 시작 시각(ms, Date.now()) — 프로토콜에 "현재까지 경과 시간" 필드가 없어 클라이언트에서 직접 잰다 */
  jobStartedAt: number | null
  error: { code: string; message: string; recovery: string } | null
  logs: LogLine[]
  logPanelOpen: boolean
  cancelling: boolean
  syncPlayback: boolean
}

export function createInitialAppState(): AppState {
  return {
    engineState: 'idle',
    selecting: false,
    input: null,
    metadata: null,
    outputPath: null,
    settings: DEFAULT_JOB_SETTINGS,
    jobId: null,
    progress: null,
    previewImage: null,
    completedOutput: null,
    completedStats: null,
    jobStartedAt: null,
    error: null,
    logs: [],
    logPanelOpen: false,
    cancelling: false,
    syncPlayback: false
  }
}

export type AppAction =
  | { kind: 'select-input-started' }
  | { kind: 'input-selected'; token: string; fileName: string }
  | { kind: 'probe-ok' }
  | { kind: 'probe-failed'; message: string }
  | { kind: 'output-selected'; path: string }
  | { kind: 'settings-changed'; settings: Partial<JobSettings> }
  | { kind: 'start-requested' }
  | { kind: 'job-started'; jobId: string }
  | { kind: 'start-failed'; message: string }
  | { kind: 'cancel-requested' }
  | { kind: 'engine-event'; event: EngineEvent; previewImage?: Uint8Array; outputToken?: string }
  | { kind: 'engine-crashed' }
  | { kind: 'snapshot'; snapshot: StateSnapshot }
  | { kind: 'toggle-log-panel' }
  | { kind: 'toggle-sync-playback' }
  | { kind: 'reset' }

let logSeq = 0
const MAX_LOG_LINES = 500

function appendLog(logs: LogLine[], level: LogLine['level'], message: string): LogLine[] {
  logSeq += 1
  const next = [...logs, { id: logSeq, level, message, timestamp: Date.now() }]
  return next.length > MAX_LOG_LINES ? next.slice(next.length - MAX_LOG_LINES) : next
}

function normalizeLogLevel(level: string): LogLine['level'] {
  if (level === 'error' || level === 'warning' || level === 'info') return level
  return 'info'
}

function applyEngineEvent(
  state: AppState,
  event: EngineEvent,
  previewImage: Uint8Array | undefined,
  outputToken: string | undefined
): AppState {
  switch (event.type) {
    case 'ready':
      return { ...state, engineState: transition(state.engineState, 'ENGINE_READY') }
    case 'metadata':
      return { ...state, metadata: event }
    case 'progress':
      return {
        ...state,
        engineState: transition(state.engineState, phaseToFsmEvent(event.phase)),
        progress: event
      }
    case 'preview':
      return previewImage ? { ...state, previewImage } : state
    case 'warning':
      return { ...state, logs: appendLog(state.logs, 'warning', event.message) }
    case 'log':
      return { ...state, logs: appendLog(state.logs, normalizeLogLevel(event.level), event.message) }
    case 'complete':
      return {
        ...state,
        engineState: transition(state.engineState, 'COMPLETE'),
        completedOutput: outputToken ? { token: outputToken } : state.completedOutput,
        completedStats: {
          uniqueFramesInferred: event.uniqueFramesInferred,
          outputFrames: event.outputFrames,
          elapsedSeconds: event.elapsedSeconds
        },
        jobId: null,
        cancelling: false
      }
    case 'cancelled':
      return {
        ...state,
        engineState: transition(state.engineState, 'CANCELLED'),
        jobId: null,
        cancelling: false
      }
    case 'error':
      return {
        ...state,
        engineState: transition(state.engineState, 'ERROR'),
        error: { code: event.code, message: event.message, recovery: event.recovery },
        jobId: null,
        cancelling: false
      }
    case 'pong':
      return state
    default:
      return state
  }
}

/** 라이브 'engine-crashed' 액션과 reload 후 snapshot.crashed 복원이 같은 문구를 보여주도록 공유한다. */
const ENGINE_CRASHED_ERROR = {
  code: 'engine_crashed',
  message: '엔진 프로세스가 예기치 않게 종료되었습니다.',
  recovery: '입력을 다시 선택해 처리를 재시도해 주세요.'
}

function deriveEngineStateFromSnapshot(snapshot: StateSnapshot): EngineState {
  // F2: crashed를 최우선으로 본다 — 창이 없거나 reload 중에 crash가 나면 라이브 push(sendToRenderer)를
  // 놓치므로, 다음 스냅숏 pull에서도 "사실은 죽어 있었다"를 다른 어떤 stale 필드보다 먼저 반영해야 한다.
  if (snapshot.crashed) return 'engine-crashed'
  if (snapshot.error) return 'error'
  if (snapshot.cancelled) return 'cancelled'
  if (snapshot.complete) return 'complete'
  if (snapshot.lastProgress) {
    const { phase } = snapshot.lastProgress
    if (phase === 'finalizing') return 'finalizing'
    if (phase === 'verifying') return 'verifying'
    return 'processing'
  }
  if (snapshot.activeJobId) return 'warming-model'
  if (snapshot.metadata) return 'ready'
  if (snapshot.input) return 'probing'
  return 'idle'
}

function applySnapshot(state: AppState, snapshot: StateSnapshot): AppState {
  return {
    ...state,
    engineState: deriveEngineStateFromSnapshot(snapshot),
    selecting: false,
    input: snapshot.input,
    metadata: snapshot.metadata,
    outputPath: snapshot.outputPath ?? state.outputPath,
    jobId: snapshot.activeJobId,
    progress: snapshot.lastProgress,
    completedOutput: snapshot.completedOutputToken ? { token: snapshot.completedOutputToken } : null,
    completedStats: snapshot.complete
      ? {
          uniqueFramesInferred: snapshot.complete.uniqueFramesInferred,
          outputFrames: snapshot.complete.outputFrames,
          elapsedSeconds: snapshot.complete.elapsedSeconds
        }
      : null,
    jobStartedAt: null,
    error: snapshot.crashed
      ? ENGINE_CRASHED_ERROR
      : snapshot.error
        ? { code: snapshot.error.code, message: snapshot.error.message, recovery: snapshot.error.recovery }
        : null,
    cancelling: false
  }
}

export function appReducer(state: AppState, action: AppAction): AppState {
  switch (action.kind) {
    case 'select-input-started':
      return { ...state, selecting: true }
    case 'input-selected':
      return {
        ...state,
        engineState: transition(state.engineState, 'SELECT_INPUT'),
        selecting: false,
        input: { token: action.token, fileName: action.fileName },
        metadata: null,
        progress: null,
        previewImage: null,
        completedOutput: null,
        completedStats: null,
        jobStartedAt: null,
        error: null,
        jobId: null,
        cancelling: false,
        logs: []
      }
    case 'probe-ok':
      return { ...state, engineState: transition(state.engineState, 'PROBE_OK') }
    case 'probe-failed':
      return {
        ...state,
        selecting: false,
        engineState: transition(state.engineState, 'PROBE_FAILED'),
        error: { code: 'probe_failed', message: action.message, recovery: '다른 파일을 선택하거나 다시 시도해 주세요.' }
      }
    case 'output-selected':
      return { ...state, outputPath: action.path }
    case 'settings-changed':
      return { ...state, settings: { ...state.settings, ...action.settings } }
    case 'start-requested':
      return {
        ...state,
        engineState: transition(state.engineState, 'START'),
        progress: null,
        previewImage: null,
        completedOutput: null,
        completedStats: null,
        jobStartedAt: Date.now(),
        error: null,
        logs: [],
        cancelling: false
      }
    case 'job-started':
      return { ...state, jobId: action.jobId }
    case 'start-failed':
      return {
        ...state,
        engineState: transition(state.engineState, 'ERROR'),
        error: { code: 'start_failed', message: action.message, recovery: '설정을 확인하고 다시 시도해 주세요.' }
      }
    case 'cancel-requested':
      return { ...state, cancelling: true }
    case 'engine-event':
      return applyEngineEvent(state, action.event, action.previewImage, action.outputToken)
    case 'engine-crashed':
      return {
        ...state,
        engineState: transition(state.engineState, 'ENGINE_CRASHED'),
        cancelling: false,
        jobId: null,
        error: ENGINE_CRASHED_ERROR
      }
    case 'snapshot':
      return applySnapshot(state, action.snapshot)
    case 'toggle-log-panel':
      return { ...state, logPanelOpen: !state.logPanelOpen }
    case 'toggle-sync-playback':
      return { ...state, syncPlayback: !state.syncPlayback }
    case 'reset':
      return { ...createInitialAppState(), settings: state.settings, syncPlayback: state.syncPlayback }
    default:
      return state
  }
}
