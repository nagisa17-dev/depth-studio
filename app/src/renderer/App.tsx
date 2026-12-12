// 최상위 레이아웃 조립 — 헤더 + 3열 본문 + 하단 상태바, reducer/IPC 구독 배선 (electron_architecture.md §5)
import { useEffect, useReducer, useRef } from 'react'
import { Header } from './components/Header'
import { applySelection, InputColumn } from './components/InputColumn'
import { OutputColumn } from './components/OutputColumn'
import { SettingsPanel, startJobFlow } from './components/SettingsPanel'
import { StatusBar } from './components/StatusBar'
import { useSyncedPlayback } from './hooks/useSyncedPlayback'
import { useDepthStudioEvents } from './ipc/useDepthStudioEvents'
import { appReducer, createInitialAppState } from './state/appReducer'

// F11: 빌드 시점 상수 — prod 빌드에서는 false로 치환돼 아래 useEffect 본문 전체가 첫 줄에서 return하는
// 죽은 코드가 되고, minify 단계에서 window.__DEPTH_STUDIO_TEST__ 관련 코드가 번들에서 실제로 제거된다.
const IS_TEST_BUILD = typeof __DEPTH_TEST_BUILD__ !== 'undefined' && __DEPTH_TEST_BUILD__

export function App() {
  const [state, dispatch] = useReducer(appReducer, undefined, createInitialAppState)
  const inputVideoRef = useRef<HTMLVideoElement | null>(null)
  const outputVideoRef = useRef<HTMLVideoElement | null>(null)

  useDepthStudioEvents(dispatch)
  useSyncedPlayback(state.syncPlayback, inputVideoRef, outputVideoRef)

  // 매 렌더마다 최신 state를 반영 — 아래 __TEST__ 훅은 마운트 시 한 번만 설치되므로(deps=[]),
  // 훅 내부에서 "지금" 상태를 읽으려면 클로저가 아니라 ref를 거쳐야 한다(stale closure 방지).
  const stateRef = useRef(state)
  stateRef.current = state

  // __TEST__ 훅 — 테스트 빌드(__DEPTH_TEST_BUILD__)에서 DEPTH_TEST=1일 때만 preload가
  // window.depthStudio.__TEST__를 노출한다.
  //
  // triggerStart(기존, real-engine.spec.ts/packaged.spec.ts용): Playwright는 네이티브 파일 대화상자나 probe
  // 왕복을 구동할 수 없으므로, SELECT_INPUT/PROBE_OK/START 로컬 전이를 합성해 FSM을 starting-engine까지
  // 동기적으로 밀어 넣은 "뒤"에 실제 IPC(__TEST__.triggerStart)를 호출한다 — start 파이프라인 자체가 끝까지
  // 도는지는 여전히 유효한 신호라 남겨 둔다.
  //
  // selectInputForTest/startForTest(F1/L-014, real-flow.spec.ts용): triggerStart의 합성 디스패치는 FSM
  // 전이만 흉내 낼 뿐, 실제로는 probe를 왕복하지 않으므로 엔진이 "probe 시점에 spawn되어 수명 전체에 1회만
  // ready를 보낸다"는 실사용 타이밍을 재현하지 못한다 — 그래서 그 타이밍에 의존하는 버그(F1)를 이 훅으로는
  // 절대 잡을 수 없었다. 아래 두 훅은 지름길로 가지 않고 InputColumn/SettingsPanel의 실제 클릭 핸들러와
  // 완전히 같은 함수(applySelection/startJobFlow)를 그대로 호출해, 네이티브 대화상자만 건너뛴 채 나머지는
  // 실제 버튼을 눌렀을 때와 동일한 코드 경로(진짜 probe 왕복 -> 진짜 엔진 spawn+ready -> 진짜 start)를 탄다.
  useEffect(() => {
    if (!IS_TEST_BUILD) return
    const testApi = window.depthStudio.__TEST__
    if (!testApi) return

    window.__DEPTH_STUDIO_TEST__ = {
      async triggerStart(inputPath, outputPath, settings) {
        dispatch({ kind: 'input-selected', token: 'pending', fileName: inputPath.split('/').pop() ?? inputPath })
        dispatch({ kind: 'probe-ok' })
        dispatch({ kind: 'output-selected', path: outputPath })
        dispatch({ kind: 'start-requested' })
        const { jobId } = await testApi.triggerStart(inputPath, outputPath, settings)
        dispatch({ kind: 'job-started', jobId })
      },
      async selectInputForTest(inputPath) {
        // InputColumn.tsx의 handleBrowseClick과 완전히 같은 try/catch 모양 — probe 실패 시에도 실제 버튼과
        // 동일하게 probe-failed를 디스패치해야 FSM이 error로 전이하고 selecting 잠금이 풀린다.
        dispatch({ kind: 'select-input-started' })
        try {
          const result = await testApi.selectInputForTest(inputPath)
          await applySelection(dispatch, result)
        } catch (err) {
          dispatch({ kind: 'probe-failed', message: err instanceof Error ? err.message : String(err) })
        }
      },
      async startForTest(outputPath, settings) {
        const resolvedOutputPath = await testApi.selectOutputForTest(outputPath)
        dispatch({ kind: 'output-selected', path: resolvedOutputPath })
        await startJobFlow(dispatch, { ...stateRef.current.settings, ...settings })
      },
      getDebugSnapshot() {
        // preview <img>는 engineState==='complete'가 되면 DOM에서 사라진다(완료 <video>로 교체) — 실엔진은
        // 전체 job이 ~3초 안에 끝날 수 있어 "지금 DOM에 img가 있는가"로 검증하면 경합이 생긴다. previewImage는
        // 새 job이 시작되기 전까지 reducer가 절대 지우지 않으므로, 완료 뒤에도 "이번 job 중 한 번이라도 preview를
        // 받았는가"를 안전하게 알 수 있다. progress도 마찬가지로 complete 이후에도 마지막 값을 유지한다.
        const s = stateRef.current
        return {
          engineState: s.engineState,
          previewReceived: s.previewImage !== null,
          lastInferenceFps: s.progress?.inferenceFps ?? null
        }
      }
    }

    return () => {
      delete window.__DEPTH_STUDIO_TEST__
    }
  }, [])

  return (
    <div className="app-shell">
      <Header
        syncPlayback={state.syncPlayback}
        onToggleSyncPlayback={() => dispatch({ kind: 'toggle-sync-playback' })}
        computeUnits={state.settings.computeUnits}
      />
      <main className="app-main">
        <InputColumn state={state} dispatch={dispatch} videoRef={inputVideoRef} />
        <OutputColumn state={state} videoRef={outputVideoRef} />
        <SettingsPanel state={state} dispatch={dispatch} />
      </main>
      <StatusBar state={state} dispatch={dispatch} />
    </div>
  )
}
