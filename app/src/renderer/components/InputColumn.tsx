// INPUT 열 — drag&drop + 파일 선택 + 원본 재생 + 메타데이터 (depth_plan.md §7.2)
import { useCallback, type DragEvent, type RefObject } from 'react'
import type { InputSelectionResult } from '../../shared/messages'
import { canSelectInput } from '../state/fsm'
import type { AppAction, AppState } from '../state/appReducer'

interface InputColumnProps {
  state: AppState
  dispatch: (action: AppAction) => void
  videoRef: RefObject<HTMLVideoElement | null>
}

// F1: App.tsx의 __TEST__.selectInputForTest 훅이 그대로 재사용한다 — "실제 버튼 클릭과 같은 디스패치 순서"를
// 테스트 훅이 별도로 베껴 적으면 둘이 갈라질 때 테스트가 실사용과 다른 경로를 검증하게 된다(L-014).
export async function applySelection(dispatch: (action: AppAction) => void, result: InputSelectionResult | null): Promise<void> {
  if (!result) return
  dispatch({ kind: 'input-selected', token: result.token, fileName: result.fileName })
  dispatch({ kind: 'engine-event', event: result.meta })
  dispatch({ kind: 'probe-ok' })
}

function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.round(seconds))
  const m = Math.floor(total / 60)
  const s = total % 60
  return `${m}:${s.toString().padStart(2, '0')}`
}

export function InputColumn({ state, dispatch, videoRef }: InputColumnProps) {
  // F9: engineState만으로는 selectInput()/getDroppedPath()의 probe round-trip이 끝나기 전까지 아무것도
  // 안 바뀐다(비동기 호출이 끝나야 input-selected/probe-failed가 디스패치됨) — state.selecting이 그 사이
  // 겹치는 두 번째 클릭/드롭을 막는다.
  const canSelect = canSelectInput(state.engineState) && !state.selecting

  const handleBrowseClick = useCallback(async () => {
    if (!canSelect) return
    dispatch({ kind: 'select-input-started' })
    try {
      const result = await window.depthStudio.selectInput()
      await applySelection(dispatch, result)
    } catch (err) {
      dispatch({ kind: 'probe-failed', message: err instanceof Error ? err.message : String(err) })
    }
  }, [canSelect, dispatch])

  const handleDragOver = useCallback((event: DragEvent<HTMLDivElement>) => {
    event.preventDefault()
  }, [])

  const handleDrop = useCallback(
    (event: DragEvent<HTMLDivElement>) => {
      event.preventDefault()
      if (!canSelect) return
      const file = event.dataTransfer.files[0]
      if (!file) return
      dispatch({ kind: 'select-input-started' })
      void (async () => {
        try {
          const result = await window.depthStudio.getDroppedPath(file)
          await applySelection(dispatch, result)
        } catch (err) {
          dispatch({ kind: 'probe-failed', message: err instanceof Error ? err.message : String(err) })
        }
      })()
    },
    [canSelect, dispatch]
  )

  const videoSrc = state.input ? `depthmedia://${state.input.token}` : undefined

  return (
    <section className="column column--input" aria-labelledby="input-column-heading">
      <h2 id="input-column-heading" className="column__heading">
        INPUT — 원본 영상
      </h2>
      <div className="dropzone" onDrop={handleDrop} onDragOver={handleDragOver} aria-disabled={!canSelect}>
        {state.input ? (
          <video ref={videoRef} className="preview-video" src={videoSrc} controls aria-label={`원본 영상: ${state.input.fileName}`} />
        ) : (
          <p className="dropzone__placeholder">영상을 여기로 드래그하거나 아래 버튼으로 선택하세요.</p>
        )}
      </div>
      <button type="button" className="button button--secondary" onClick={() => void handleBrowseClick()} disabled={!canSelect}>
        영상 선택…
      </button>
      {state.metadata && (
        <dl className="metadata-list" aria-label="입력 영상 메타데이터">
          <div>
            <dt>파일명</dt>
            <dd>{state.input?.fileName}</dd>
          </div>
          <div>
            <dt>길이</dt>
            <dd>{formatDuration(state.metadata.durationSeconds)}</dd>
          </div>
          <div>
            <dt>해상도</dt>
            <dd>
              {state.metadata.width}×{state.metadata.height}
            </dd>
          </div>
          <div>
            <dt>회전</dt>
            <dd>{state.metadata.rotationDegrees}°</dd>
          </div>
          <div>
            <dt>원본 FPS</dt>
            <dd>{state.metadata.sourceFps.toFixed(2)}</dd>
          </div>
          <div>
            <dt>코덱</dt>
            <dd>{state.metadata.codec}</dd>
          </div>
        </dl>
      )}
    </section>
  )
}
