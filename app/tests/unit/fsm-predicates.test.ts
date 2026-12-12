// fsm.ts의 파생 predicate(isCancelable/isStartable/isJobActive/canSelectInput) 단위 테스트.
// fsm.test.ts는 transition() 표 자체만 다루므로, 여기서는 그 위에 얹힌 UI 판단 함수들을 직접 검증한다.
// F7: isCancelable이 finalizing/verifying(커밋 지점 이후)을 더 이상 포함하지 않게 좁혀졌고, 그 여파로
// canSelectInput/isJobActive가 새로 분리됐다 — 이 경계를 명시적으로 고정한다.
import { describe, expect, it } from 'vitest'
import { canSelectInput, isCancelable, isJobActive, isStartable, type EngineState } from '../../src/renderer/state/fsm'

const ALL_STATES: EngineState[] = [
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

describe('isCancelable', () => {
  it('starting-engine/warming-model/processing에서만 true다', () => {
    const expectedTrue = new Set<EngineState>(['starting-engine', 'warming-model', 'processing'])
    for (const state of ALL_STATES) {
      expect(isCancelable(state)).toBe(expectedTrue.has(state))
    }
  })

  it('F7: finalizing/verifying(커밋 지점 이후)에서는 false다 — 네이티브가 이 구간의 cancel을 무시하므로', () => {
    expect(isCancelable('finalizing')).toBe(false)
    expect(isCancelable('verifying')).toBe(false)
  })
})

describe('isJobActive', () => {
  it('starting-engine/warming-model/processing/finalizing/verifying에서 true다(isCancelable의 상위집합)', () => {
    const expectedTrue = new Set<EngineState>(['starting-engine', 'warming-model', 'processing', 'finalizing', 'verifying'])
    for (const state of ALL_STATES) {
      expect(isJobActive(state)).toBe(expectedTrue.has(state))
    }
  })

  it('isCancelable(state)가 true면 isJobActive(state)도 항상 true다(부분집합 불변식)', () => {
    for (const state of ALL_STATES) {
      if (isCancelable(state)) expect(isJobActive(state)).toBe(true)
    }
  })
})

describe('isStartable', () => {
  it('ready에서만 true다', () => {
    for (const state of ALL_STATES) {
      expect(isStartable(state)).toBe(state === 'ready')
    }
  })
})

describe('canSelectInput', () => {
  it('probing과 isJobActive인 상태를 제외한 모든 상태에서 true다', () => {
    for (const state of ALL_STATES) {
      const expected = state !== 'probing' && !isJobActive(state)
      expect(canSelectInput(state)).toBe(expected)
    }
  })

  it('finalizing/verifying 중에는 입력을 재선택할 수 없다(job이 여전히 진행 중)', () => {
    expect(canSelectInput('finalizing')).toBe(false)
    expect(canSelectInput('verifying')).toBe(false)
  })
})
