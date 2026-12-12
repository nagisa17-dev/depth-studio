// appReducer 단위 테스트 — fsm.test.ts는 순수 전이표만 다루므로, 여기서는 그 위에 얹힌 메타데이터/설정/
// 진행률/완료 통계 등 상태 필드 관리를 검증한다. computeUnits 필드 추가(Phase 2 통합) 회귀 방지 포함.
import { describe, expect, it } from 'vitest'
import { appReducer, createInitialAppState } from '../../src/renderer/state/appReducer'
import { DEFAULT_JOB_SETTINGS } from '../../src/shared/protocol'

describe('appReducer — settings-changed', () => {
  it('computeUnits만 바꾸면 나머지 설정은 그대로 유지된다', () => {
    const state = createInitialAppState()
    const next = appReducer(state, { kind: 'settings-changed', settings: { computeUnits: 'ane' } })
    expect(next.settings).toEqual({ ...DEFAULT_JOB_SETTINGS, computeUnits: 'ane' })
    // 설정 변경은 FSM 상태에 영향을 주지 않는다.
    expect(next.engineState).toBe('idle')
  })

  it.each(['all', 'ane', 'gpu', 'cpu'] as const)('computeUnits=%s로 갱신할 수 있다', (computeUnits) => {
    const state = createInitialAppState()
    const next = appReducer(state, { kind: 'settings-changed', settings: { computeUnits } })
    expect(next.settings.computeUnits).toBe(computeUnits)
  })

  it('여러 필드를 한 번에 바꿀 수 있고, 나머지는 이전 값을 유지한다', () => {
    const state = createInitialAppState()
    const next = appReducer(state, { kind: 'settings-changed', settings: { maxSide: 0, previewFps: 0 } })
    expect(next.settings.maxSide).toBe(0)
    expect(next.settings.previewFps).toBe(0)
    expect(next.settings.style).toBe(DEFAULT_JOB_SETTINGS.style)
    expect(next.settings.computeUnits).toBe(DEFAULT_JOB_SETTINGS.computeUnits)
  })
})

describe('appReducer — input-selected', () => {
  it('입력 선택 시 FSM이 probing으로 전이하고 이전 job 잔재를 지운다', () => {
    const state = { ...createInitialAppState(), engineState: 'ready' as const, error: { code: 'x', message: 'x', recovery: 'x' } }
    const next = appReducer(state, { kind: 'input-selected', token: 'tok-1', fileName: 'in.mp4' })
    expect(next.engineState).toBe('probing')
    expect(next.input).toEqual({ token: 'tok-1', fileName: 'in.mp4' })
    expect(next.error).toBeNull()
    expect(next.metadata).toBeNull()
  })
})

describe('appReducer — engine-event(progress/complete)', () => {
  it('progress 이벤트를 받으면 processing으로 전이하고 progress를 저장한다', () => {
    const state = { ...createInitialAppState(), engineState: 'warming-model' as const }
    const next = appReducer(state, {
      kind: 'engine-event',
      event: {
        version: 1,
        type: 'progress',
        jobId: 'job-1',
        phase: 'processing',
        completed: 10,
        total: 100,
        inferenceFps: 42.5,
        outputFps: 30,
        etaSeconds: 5
      }
    })
    expect(next.engineState).toBe('processing')
    expect(next.progress?.inferenceFps).toBe(42.5)
  })

  it('complete 이벤트를 받으면 completedStats/completedOutput을 채우고 jobId를 비운다', () => {
    const state = { ...createInitialAppState(), engineState: 'processing' as const, jobId: 'job-1' }
    const next = appReducer(state, {
      kind: 'engine-event',
      outputToken: 'out-token-1',
      event: {
        version: 1,
        type: 'complete',
        jobId: 'job-1',
        outputPath: '/tmp/out.mp4',
        uniqueFramesInferred: 120,
        outputFrames: 150,
        elapsedSeconds: 3.2
      }
    })
    expect(next.engineState).toBe('complete')
    expect(next.completedOutput).toEqual({ token: 'out-token-1' })
    expect(next.completedStats).toEqual({ uniqueFramesInferred: 120, outputFrames: 150, elapsedSeconds: 3.2 })
    expect(next.jobId).toBeNull()
  })

  it('progress가 유지된 채로 complete가 와도 상태바가 마지막 progress를 계속 보여줄 수 있도록 progress를 지우지 않는다', () => {
    const withProgress = appReducer(
      { ...createInitialAppState(), engineState: 'processing' as const },
      {
        kind: 'engine-event',
        event: {
          version: 1,
          type: 'progress',
          jobId: 'job-1',
          phase: 'processing',
          completed: 150,
          total: 150,
          inferenceFps: 40,
          outputFps: 30,
          etaSeconds: 0
        }
      }
    )
    const completed = appReducer(withProgress, {
      kind: 'engine-event',
      event: {
        version: 1,
        type: 'complete',
        jobId: 'job-1',
        outputPath: '/tmp/out.mp4',
        uniqueFramesInferred: 120,
        outputFrames: 150,
        elapsedSeconds: 3.2
      }
    })
    expect(completed.progress?.inferenceFps).toBe(40)
  })

  it('error 이벤트는 message/recovery를 그대로 보존해 저장한다', () => {
    const state = { ...createInitialAppState(), engineState: 'processing' as const }
    const next = appReducer(state, {
      kind: 'engine-event',
      event: {
        version: 1,
        type: 'error',
        jobId: 'job-1',
        code: 'invalid_settings',
        message: '알 수 없는 computeUnits: quantum',
        recovery: 'all/ane/gpu/cpu 중 하나를 사용하세요.'
      }
    })
    expect(next.engineState).toBe('error')
    expect(next.error).toEqual({
      code: 'invalid_settings',
      message: '알 수 없는 computeUnits: quantum',
      recovery: 'all/ane/gpu/cpu 중 하나를 사용하세요.'
    })
  })
})

describe('appReducer — engine-crashed / reset', () => {
  it('engine-crashed는 engine-crashed 상태로 전이하고 사용자용 오류를 채운다', () => {
    const state = { ...createInitialAppState(), engineState: 'processing' as const, jobId: 'job-1' }
    const next = appReducer(state, { kind: 'engine-crashed' })
    expect(next.engineState).toBe('engine-crashed')
    expect(next.jobId).toBeNull()
    expect(next.error?.code).toBe('engine_crashed')
  })

  it('reset은 idle로 돌아가되 settings와 syncPlayback은 보존한다', () => {
    const state = {
      ...createInitialAppState(),
      engineState: 'complete' as const,
      settings: { ...DEFAULT_JOB_SETTINGS, computeUnits: 'gpu' as const },
      syncPlayback: true
    }
    const next = appReducer(state, { kind: 'reset' })
    expect(next.engineState).toBe('idle')
    expect(next.settings.computeUnits).toBe('gpu')
    expect(next.syncPlayback).toBe(true)
  })
})

describe('appReducer — toggle 액션', () => {
  it('toggle-log-panel은 logPanelOpen을 뒤집는다', () => {
    const state = createInitialAppState()
    expect(state.logPanelOpen).toBe(false)
    const next = appReducer(state, { kind: 'toggle-log-panel' })
    expect(next.logPanelOpen).toBe(true)
    expect(appReducer(next, { kind: 'toggle-log-panel' }).logPanelOpen).toBe(false)
  })

  it('toggle-sync-playback은 syncPlayback을 뒤집는다', () => {
    const state = createInitialAppState()
    const next = appReducer(state, { kind: 'toggle-sync-playback' })
    expect(next.syncPlayback).toBe(true)
  })
})
