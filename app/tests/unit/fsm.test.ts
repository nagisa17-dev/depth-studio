// FSM 전이표 테스트 — 상태 12종 x 이벤트 13종 전 조합, 정의되지 않은 조합은 "무시"(원상태 유지)를 검증한다.
// 기대값은 src/renderer/state/fsm.ts 구현을 그대로 가져오지 않고 depth_plan.md §7.4 스펙을 보고 손으로 옮겨 적었다
// (구현 오타·전이 누락을 잡아내기 위해 독립적으로 작성).
import { describe, expect, it } from 'vitest'
import { ENGINE_STATES, FSM_EVENTS, transition, type EngineState, type FsmEvent } from '../../src/renderer/state/fsm'

const EXPECTED: Record<EngineState, Record<FsmEvent, EngineState>> = {
  idle: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'idle',
    PROBE_FAILED: 'idle',
    START: 'idle',
    ENGINE_READY: 'idle',
    PROGRESS_PROCESSING: 'idle',
    PROGRESS_FINALIZING: 'idle',
    PROGRESS_VERIFYING: 'idle',
    COMPLETE: 'idle',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'idle'
  },
  probing: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'ready',
    PROBE_FAILED: 'error',
    START: 'probing',
    ENGINE_READY: 'probing',
    PROGRESS_PROCESSING: 'probing',
    PROGRESS_FINALIZING: 'probing',
    PROGRESS_VERIFYING: 'probing',
    COMPLETE: 'probing',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'probing'
  },
  ready: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'ready',
    PROBE_FAILED: 'ready',
    START: 'starting-engine',
    ENGINE_READY: 'ready',
    PROGRESS_PROCESSING: 'ready',
    PROGRESS_FINALIZING: 'ready',
    PROGRESS_VERIFYING: 'ready',
    COMPLETE: 'ready',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'ready'
  },
  // F1: 실제 엔진은 probe 시점에 spawn되어 수명 전체에 1회만 ready를 보낸다 — starting-engine/warming-model은
  // ENGINE_READY를 기다리지 않고 progress/complete를 직접 받아 전이해야 실사용에서 멈추지 않는다.
  'starting-engine': {
    SELECT_INPUT: 'starting-engine',
    PROBE_OK: 'starting-engine',
    PROBE_FAILED: 'starting-engine',
    START: 'starting-engine',
    ENGINE_READY: 'warming-model',
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'starting-engine'
  },
  'warming-model': {
    SELECT_INPUT: 'warming-model',
    PROBE_OK: 'warming-model',
    PROBE_FAILED: 'warming-model',
    START: 'warming-model',
    ENGINE_READY: 'warming-model',
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'warming-model'
  },
  processing: {
    SELECT_INPUT: 'processing',
    PROBE_OK: 'processing',
    PROBE_FAILED: 'processing',
    START: 'processing',
    ENGINE_READY: 'processing',
    PROGRESS_PROCESSING: 'processing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'processing'
  },
  finalizing: {
    SELECT_INPUT: 'finalizing',
    PROBE_OK: 'finalizing',
    PROBE_FAILED: 'finalizing',
    START: 'finalizing',
    ENGINE_READY: 'finalizing',
    PROGRESS_PROCESSING: 'finalizing',
    PROGRESS_FINALIZING: 'finalizing',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'finalizing'
  },
  verifying: {
    SELECT_INPUT: 'verifying',
    PROBE_OK: 'verifying',
    PROBE_FAILED: 'verifying',
    START: 'verifying',
    ENGINE_READY: 'verifying',
    PROGRESS_PROCESSING: 'verifying',
    PROGRESS_FINALIZING: 'verifying',
    PROGRESS_VERIFYING: 'verifying',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'verifying'
  },
  complete: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'complete',
    PROBE_FAILED: 'complete',
    START: 'complete',
    ENGINE_READY: 'complete',
    PROGRESS_PROCESSING: 'complete',
    PROGRESS_FINALIZING: 'complete',
    PROGRESS_VERIFYING: 'complete',
    COMPLETE: 'complete',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'idle'
  },
  cancelled: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'cancelled',
    PROBE_FAILED: 'cancelled',
    START: 'cancelled',
    ENGINE_READY: 'cancelled',
    PROGRESS_PROCESSING: 'cancelled',
    PROGRESS_FINALIZING: 'cancelled',
    PROGRESS_VERIFYING: 'cancelled',
    COMPLETE: 'cancelled',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'idle'
  },
  'engine-crashed': {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'engine-crashed',
    PROBE_FAILED: 'engine-crashed',
    START: 'engine-crashed',
    ENGINE_READY: 'engine-crashed',
    PROGRESS_PROCESSING: 'engine-crashed',
    PROGRESS_FINALIZING: 'engine-crashed',
    PROGRESS_VERIFYING: 'engine-crashed',
    COMPLETE: 'engine-crashed',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'idle'
  },
  error: {
    SELECT_INPUT: 'probing',
    PROBE_OK: 'error',
    PROBE_FAILED: 'error',
    START: 'error',
    ENGINE_READY: 'error',
    PROGRESS_PROCESSING: 'error',
    PROGRESS_FINALIZING: 'error',
    PROGRESS_VERIFYING: 'error',
    COMPLETE: 'error',
    CANCELLED: 'cancelled',
    ENGINE_CRASHED: 'engine-crashed',
    ERROR: 'error',
    RESET: 'idle'
  }
}

describe('fsm transition table (전 상태 x 전 이벤트)', () => {
  it(`상태 ${ENGINE_STATES.length}종 x 이벤트 ${FSM_EVENTS.length}종 = ${ENGINE_STATES.length * FSM_EVENTS.length}개 조합을 모두 커버한다`, () => {
    expect(Object.keys(EXPECTED).length).toBe(ENGINE_STATES.length)
    for (const state of ENGINE_STATES) {
      expect(Object.keys(EXPECTED[state]).length).toBe(FSM_EVENTS.length)
    }
  })

  for (const state of ENGINE_STATES) {
    describe(`state=${state}`, () => {
      for (const event of FSM_EVENTS) {
        const expected = EXPECTED[state][event]
        const label = expected === state ? `${event} -> (무시, ${state} 유지)` : `${event} -> ${expected}`
        it(label, () => {
          expect(transition(state, event)).toBe(expected)
        })
      }
    })
  }
})
