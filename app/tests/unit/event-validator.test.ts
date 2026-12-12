// event-validator 단위 테스트 — F5. 엔진(신뢰 경계 밖)이 보낸 raw JSON을 무검증 캐스팅하지 않고
// 구조를 실제로 검증하는지 확인한다 — 각 이벤트 타입의 정상 케이스 + 필드 누락/타입 오기재/미지 타입.
import { describe, expect, it } from 'vitest'
import { EventValidationError, parseEngineEvent } from '../../src/main/event-validator'

describe('parseEngineEvent', () => {
  it('ready/pong은 필드 없이도 통과한다', () => {
    expect(parseEngineEvent({ version: 1, type: 'ready' })).toEqual({ version: 1, type: 'ready' })
    expect(parseEngineEvent({ version: 1, type: 'pong' })).toEqual({ version: 1, type: 'pong' })
  })

  it('metadata 정상 케이스는 requestId 없이도, 있어도 통과한다', () => {
    const base = {
      version: 1,
      type: 'metadata',
      jobId: '',
      durationSeconds: 12.5,
      width: 1920,
      height: 1080,
      rotationDegrees: 0,
      sourceFps: 29.97,
      codec: 'h264'
    }
    expect(parseEngineEvent(base)).toEqual({ ...base, requestId: undefined })
    expect(parseEngineEvent({ ...base, requestId: 'req-1' })).toEqual({ ...base, requestId: 'req-1' })
  })

  it('progress 정상 케이스 — F8 필드(uniqueCompleted/outputCompleted) 포함 필수', () => {
    const event = {
      version: 1,
      type: 'progress',
      jobId: 'job-1',
      phase: 'processing',
      completed: 10,
      total: 100,
      uniqueCompleted: 8,
      outputCompleted: 10,
      inferenceFps: 37.4,
      outputFps: 30,
      etaSeconds: 12.1
    }
    expect(parseEngineEvent(event)).toEqual(event)
  })

  it('progress에서 uniqueCompleted/outputCompleted가 빠지면 거부한다', () => {
    const event = {
      version: 1,
      type: 'progress',
      jobId: 'job-1',
      phase: 'processing',
      completed: 10,
      total: 100,
      inferenceFps: 37.4,
      outputFps: 30,
      etaSeconds: 12.1
    }
    expect(() => parseEngineEvent(event)).toThrow(EventValidationError)
  })

  it('complete/cancelled/error/warning/log/preview 정상 케이스', () => {
    expect(
      parseEngineEvent({
        version: 1,
        type: 'complete',
        jobId: 'job-1',
        outputPath: '/tmp/out.mp4',
        uniqueFramesInferred: 90,
        outputFrames: 100,
        elapsedSeconds: 30.2
      })
    ).toMatchObject({ type: 'complete', outputFrames: 100 })

    expect(parseEngineEvent({ version: 1, type: 'cancelled', jobId: 'job-1' })).toEqual({
      version: 1,
      type: 'cancelled',
      jobId: 'job-1'
    })

    expect(
      parseEngineEvent({
        version: 1,
        type: 'error',
        code: 'invalid_settings',
        message: '오류',
        recovery: '복구 방법'
      })
    ).toEqual({
      version: 1,
      type: 'error',
      jobId: undefined,
      code: 'invalid_settings',
      message: '오류',
      recovery: '복구 방법',
      requestId: undefined
    })

    expect(parseEngineEvent({ version: 1, type: 'warning', code: 'no_such_job', message: '경고' })).toEqual({
      version: 1,
      type: 'warning',
      jobId: undefined,
      code: 'no_such_job',
      message: '경고'
    })

    expect(parseEngineEvent({ version: 1, type: 'log', level: 'info', message: '로그' })).toEqual({
      version: 1,
      type: 'log',
      level: 'info',
      message: '로그'
    })

    expect(parseEngineEvent({ version: 1, type: 'preview', jobId: 'job-1' })).toEqual({
      version: 1,
      type: 'preview',
      jobId: 'job-1'
    })
  })

  it('object가 아닌 raw 값은 거부한다', () => {
    expect(() => parseEngineEvent(null)).toThrow(EventValidationError)
    expect(() => parseEngineEvent('progress')).toThrow(EventValidationError)
    expect(() => parseEngineEvent(42)).toThrow(EventValidationError)
    expect(() => parseEngineEvent([1, 2, 3])).toThrow(EventValidationError)
  })

  it("type 필드가 없거나 string이 아니면 거부한다", () => {
    expect(() => parseEngineEvent({})).toThrow(EventValidationError)
    expect(() => parseEngineEvent({ type: 42 })).toThrow(EventValidationError)
  })

  it('알 수 없는 type은 거부한다', () => {
    expect(() => parseEngineEvent({ type: 'unknown-future-event' })).toThrow(EventValidationError)
  })

  it('필수 문자열 필드가 숫자로 오면 거부한다(타입 오기재)', () => {
    expect(() =>
      parseEngineEvent({ version: 1, type: 'error', code: 42, message: '오류', recovery: '복구' })
    ).toThrow(EventValidationError)
  })

  it('필수 숫자 필드가 비유한(Infinity/NaN)이면 거부한다', () => {
    const badProgress = {
      version: 1,
      type: 'progress',
      jobId: 'job-1',
      phase: 'processing',
      completed: 10,
      total: 100,
      uniqueCompleted: 8,
      outputCompleted: 10,
      inferenceFps: Infinity,
      outputFps: 30,
      etaSeconds: 12.1
    }
    expect(() => parseEngineEvent(badProgress)).toThrow(EventValidationError)
  })

  it('optional 필드가 있는데 string이 아니면 거부한다', () => {
    expect(() =>
      parseEngineEvent({
        version: 1,
        type: 'metadata',
        jobId: '',
        durationSeconds: 1,
        width: 1,
        height: 1,
        rotationDegrees: 0,
        sourceFps: 30,
        codec: 'h264',
        requestId: 42
      })
    ).toThrow(EventValidationError)
  })
})
