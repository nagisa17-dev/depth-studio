// OUTPUT 열 — 대기 placeholder -> 처리 중 preview <img> -> 완료 후 <video> (depth_plan.md §7.2)
import { useEffect, useState, type RefObject } from 'react'
import type { AppState } from '../state/appReducer'

interface OutputColumnProps {
  state: AppState
  videoRef: RefObject<HTMLVideoElement | null>
}

function placeholderText(state: AppState): string {
  if (state.engineState === 'idle' || state.engineState === 'probing' || state.engineState === 'ready') {
    return '처리를 시작하면 여기에 미리보기가 표시됩니다.'
  }
  return '대기 중…'
}

export function OutputColumn({ state, videoRef }: OutputColumnProps) {
  const [previewUrl, setPreviewUrl] = useState<string | null>(null)

  // preview 바이트(Uint8Array)가 새로 도착할 때만 Blob object URL을 새로 만들고, 교체 직전 이전 URL을 해제한다.
  useEffect(() => {
    if (!state.previewImage) return
    const blob = new Blob([state.previewImage as BlobPart], { type: 'image/jpeg' })
    const url = URL.createObjectURL(blob)
    setPreviewUrl(url)
    return () => URL.revokeObjectURL(url)
  }, [state.previewImage])

  const showResultVideo = state.engineState === 'complete' && state.completedOutput !== null
  const showPreview = !showResultVideo && previewUrl !== null

  return (
    <section className="column column--output" aria-labelledby="output-column-heading">
      <h2 id="output-column-heading" className="column__heading">
        OUTPUT — 뎁스맵 영상
      </h2>
      <div className="output-stage">
        {showResultVideo && state.completedOutput ? (
          <video
            ref={videoRef}
            className="preview-video"
            src={`depthmedia://${state.completedOutput.token}`}
            controls
            aria-label="처리 완료된 뎁스맵 영상"
          />
        ) : showPreview ? (
          <img className="preview-image" src={previewUrl ?? undefined} alt="처리 중 축소 미리보기" />
        ) : (
          <p className="dropzone__placeholder">{placeholderText(state)}</p>
        )}
      </div>
      {showPreview && (
        <p className="output-column__note">
          미리보기 FPS는 결과 파일 FPS(30)와 다릅니다 — 부하를 낮추기 위해 최대 {state.settings.previewFps}fps로만 갱신됩니다.
        </p>
      )}
      {showResultVideo && (
        <button
          type="button"
          className="button button--secondary"
          onClick={() => {
            void window.depthStudio.revealOutput()
          }}
        >
          Finder에서 보기
        </button>
      )}
    </section>
  )
}
