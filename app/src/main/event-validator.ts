// F5: 엔진(신뢰 경계 밖 프로세스)이 보낸 프레임을 구조 검증 없이 `as EngineEvent`로 캐스팅하면 필드
// 누락/타입 오기재 같은 엔진 쪽 버그가 렌더러까지 그대로 전파돼 원인 파악이 어려운 런타임 오류로 나타난다.
// 여기서 discriminated union의 각 케이스별 필수 필드를 실제로 검사해 구조화된 오류로 막는다.
import type { EngineEvent } from '../shared/protocol'

export class EventValidationError extends Error {
  readonly raw: unknown

  constructor(message: string, raw: unknown) {
    super(message)
    this.name = 'EventValidationError'
    this.raw = raw
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function requireString(obj: Record<string, unknown>, key: string, context: string): string {
  const value = obj[key]
  if (typeof value !== 'string') {
    throw new EventValidationError(`${context}: 필드 '${key}'가 string이 아님(실측 타입 ${typeof value})`, obj)
  }
  return value
}

function requireNumber(obj: Record<string, unknown>, key: string, context: string): number {
  const value = obj[key]
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new EventValidationError(`${context}: 필드 '${key}'가 유한한 number가 아님(실측 ${JSON.stringify(value)})`, obj)
  }
  return value
}

function optionalString(obj: Record<string, unknown>, key: string, context: string): string | undefined {
  const value = obj[key]
  if (value === undefined) return undefined
  if (typeof value !== 'string') {
    throw new EventValidationError(`${context}: 필드 '${key}'가 있는데 string이 아님(실측 타입 ${typeof value})`, obj)
  }
  return value
}

/** 신뢰할 수 없는 raw 값을 EngineEvent로 검증·변환한다. 실패하면 EventValidationError를 던진다. */
export function parseEngineEvent(raw: unknown): EngineEvent {
  if (!isRecord(raw)) {
    throw new EventValidationError('이벤트가 JSON 객체가 아님', raw)
  }
  const type = raw.type
  if (typeof type !== 'string') {
    throw new EventValidationError("필드 'type'이 string이 아님", raw)
  }

  switch (type) {
    case 'ready':
      return { version: 1, type: 'ready' }
    case 'pong':
      return { version: 1, type: 'pong' }
    case 'metadata':
      return {
        version: 1,
        type: 'metadata',
        jobId: requireString(raw, 'jobId', 'metadata'),
        durationSeconds: requireNumber(raw, 'durationSeconds', 'metadata'),
        width: requireNumber(raw, 'width', 'metadata'),
        height: requireNumber(raw, 'height', 'metadata'),
        rotationDegrees: requireNumber(raw, 'rotationDegrees', 'metadata'),
        sourceFps: requireNumber(raw, 'sourceFps', 'metadata'),
        codec: requireString(raw, 'codec', 'metadata'),
        requestId: optionalString(raw, 'requestId', 'metadata')
      }
    case 'progress':
      return {
        version: 1,
        type: 'progress',
        jobId: requireString(raw, 'jobId', 'progress'),
        phase: requireString(raw, 'phase', 'progress'),
        completed: requireNumber(raw, 'completed', 'progress'),
        total: requireNumber(raw, 'total', 'progress'),
        uniqueCompleted: requireNumber(raw, 'uniqueCompleted', 'progress'),
        outputCompleted: requireNumber(raw, 'outputCompleted', 'progress'),
        inferenceFps: requireNumber(raw, 'inferenceFps', 'progress'),
        outputFps: requireNumber(raw, 'outputFps', 'progress'),
        etaSeconds: requireNumber(raw, 'etaSeconds', 'progress')
      }
    case 'preview':
      return { version: 1, type: 'preview', jobId: requireString(raw, 'jobId', 'preview') }
    case 'warning':
      return {
        version: 1,
        type: 'warning',
        jobId: optionalString(raw, 'jobId', 'warning'),
        code: requireString(raw, 'code', 'warning'),
        message: requireString(raw, 'message', 'warning')
      }
    case 'log':
      return {
        version: 1,
        type: 'log',
        level: requireString(raw, 'level', 'log'),
        message: requireString(raw, 'message', 'log')
      }
    case 'complete':
      return {
        version: 1,
        type: 'complete',
        jobId: requireString(raw, 'jobId', 'complete'),
        outputPath: requireString(raw, 'outputPath', 'complete'),
        uniqueFramesInferred: requireNumber(raw, 'uniqueFramesInferred', 'complete'),
        outputFrames: requireNumber(raw, 'outputFrames', 'complete'),
        elapsedSeconds: requireNumber(raw, 'elapsedSeconds', 'complete')
      }
    case 'cancelled':
      return { version: 1, type: 'cancelled', jobId: requireString(raw, 'jobId', 'cancelled') }
    case 'error':
      return {
        version: 1,
        type: 'error',
        jobId: optionalString(raw, 'jobId', 'error'),
        code: requireString(raw, 'code', 'error'),
        message: requireString(raw, 'message', 'error'),
        recovery: requireString(raw, 'recovery', 'error'),
        requestId: optionalString(raw, 'requestId', 'error')
      }
    default:
      throw new EventValidationError(`알 수 없는 이벤트 type: ${type}`, raw)
  }
}
