// Swift IPCProtocol(Commands/Events/JobSettings.swift)과 대칭인 TS 타입 정의 — GUI<->엔진 메시지 계약
export const IPC_PROTOCOL_VERSION = 1

/** CoreML compute units 선택 — DepthModel.swift ComputeUnitsOption과 rawValue 동일(all/ane/gpu/cpu) */
export type ComputeUnits = 'all' | 'ane' | 'gpu' | 'cpu'

export const COMPUTE_UNITS_OPTIONS: readonly ComputeUnits[] = ['all', 'ane', 'gpu', 'cpu']

/** 처리 작업 설정값 — native/DepthEngine/Sources/IPCProtocol/JobSettings.swift와 필드 동일.
 *  maxSide=0은 "원본 해상도 유지" sentinel, previewFps=0은 "preview 끄기" sentinel(엔진이 검증·확정). */
export interface JobSettings {
  fps: number
  maxSide: number
  style: 'gray' | 'inferno' | 'viridis'
  invert: boolean
  smoothing: number
  previewFps: number
  computeUnits: ComputeUnits
}

export const DEFAULT_JOB_SETTINGS: JobSettings = {
  fps: 30,
  maxSide: 768,
  style: 'gray',
  invert: false,
  smoothing: 0.35,
  previewFps: 5,
  computeUnits: 'all'
}

// ---- GUI -> 엔진 커맨드 (Commands.swift) ----

export interface ProbeCommand {
  version: 1
  type: 'probe'
  inputPath: string
  /** F9: probe 요청/응답 짝짓기용. 동시에 여러 probe가 겹칠 때 어느 응답이 어느 요청에 대한 것인지 구분한다. */
  requestId?: string
}

export interface StartCommand {
  version: 1
  type: 'start'
  jobId: string
  inputPath: string
  outputPath: string
  settings: JobSettings
}

export interface CancelCommand {
  version: 1
  type: 'cancel'
  jobId: string
}

export interface ShutdownCommand {
  version: 1
  type: 'shutdown'
}

export interface PingCommand {
  version: 1
  type: 'ping'
}

export type EngineCommand = ProbeCommand | StartCommand | CancelCommand | ShutdownCommand | PingCommand

// ---- 엔진 -> GUI 이벤트 (Events.swift) ----

export interface ReadyEvent {
  version: 1
  type: 'ready'
}

export interface MetadataEvent {
  version: 1
  type: 'metadata'
  jobId: string
  durationSeconds: number
  width: number
  height: number
  rotationDegrees: number
  sourceFps: number
  codec: string
  /** F9: 이 metadata가 응답하는 ProbeCommand.requestId — 겹치는 probe 요청 중 정답을 골라낸다. */
  requestId?: string
}

export interface ProgressEvent {
  version: 1
  type: 'progress'
  jobId: string
  /** "processing" | "finalizing" | "verifying" (F7) */
  phase: string
  /** 레거시 별칭 — outputCompleted와 항상 같은 값(하위 호환). 새 코드는 uniqueCompleted/outputCompleted를 쓴다. */
  completed: number
  total: number
  /** F8: 고유(추론) 프레임 진행 — 소스가 24/25fps 등일 때 outputCompleted와 달라진다. */
  uniqueCompleted: number
  /** F8: 출력 프레임 진행(복제 포함) — completed와 동일값. */
  outputCompleted: number
  inferenceFps: number
  outputFps: number
  etaSeconds: number
}

/** preview 이벤트 헤더 — 실제 JPEG 바이트는 같은 프레임의 payload로 전달된다 */
export interface PreviewEvent {
  version: 1
  type: 'preview'
  jobId: string
}

export interface WarningEvent {
  version: 1
  type: 'warning'
  jobId?: string
  code: string
  message: string
}

export interface LogEvent {
  version: 1
  type: 'log'
  level: string
  message: string
}

export interface CompleteEvent {
  version: 1
  type: 'complete'
  jobId: string
  outputPath: string
  uniqueFramesInferred: number
  outputFrames: number
  elapsedSeconds: number
}

export interface CancelledEvent {
  version: 1
  type: 'cancelled'
  jobId: string
}

export interface ErrorEvent {
  version: 1
  type: 'error'
  jobId?: string
  code: string
  message: string
  recovery: string
  /** F9: 이 error가 응답하는 ProbeCommand.requestId(probe 실패 경로) — jobId가 없는 probe 오류를 매칭한다. */
  requestId?: string
}

export interface PongEvent {
  version: 1
  type: 'pong'
}

export type EngineEvent =
  | ReadyEvent
  | MetadataEvent
  | ProgressEvent
  | PreviewEvent
  | WarningEvent
  | LogEvent
  | CompleteEvent
  | CancelledEvent
  | ErrorEvent
  | PongEvent

export type EngineEventType = EngineEvent['type']
