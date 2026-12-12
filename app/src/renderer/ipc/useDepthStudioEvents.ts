// main이 push하는 엔진 이벤트/스냅숏을 구독해 reducer action으로 변환하는 훅
import { useEffect, useRef } from 'react'
import type { RendererMessage } from '../../shared/messages'
import type { AppAction } from '../state/appReducer'

function toAppAction(message: RendererMessage): AppAction {
  switch (message.kind) {
    case 'engine-event':
      return {
        kind: 'engine-event',
        event: message.event,
        previewImage: message.previewImage,
        outputToken: message.outputToken
      }
    case 'engine-crashed':
      return { kind: 'engine-crashed' }
    case 'snapshot':
      return { kind: 'snapshot', snapshot: message.snapshot }
  }
}

/** 구독 등록 + 마운트 시 스냅숏 1회 pull(= did-finish-load push와의 타이밍 경쟁 방지) */
export function useDepthStudioEvents(dispatch: (action: AppAction) => void): void {
  const dispatchRef = useRef(dispatch)
  dispatchRef.current = dispatch

  useEffect(() => {
    const unsubscribe = window.depthStudio.subscribe((message) => {
      dispatchRef.current(toAppAction(message))
    })

    window.depthStudio
      .getStateSnapshot()
      .then((snapshot) => dispatchRef.current({ kind: 'snapshot', snapshot }))
      .catch(() => {
        // 초기 스냅숏 조회 실패는 치명적이지 않다 — idle 상태로 시작한다.
      })

    return unsubscribe
  }, [])
}
