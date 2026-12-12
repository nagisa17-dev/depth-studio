// 입력/출력 동시 재생 토글 — 두 <video> 사이 play/pause/seek를 상호 미러링한다(depth_plan.md §7.1)
import { useEffect, type RefObject } from 'react'

const MIRRORED_EVENTS = ['play', 'pause', 'seeked'] as const

export function useSyncedPlayback(
  enabled: boolean,
  videoARef: RefObject<HTMLVideoElement | null>,
  videoBRef: RefObject<HTMLVideoElement | null>
): void {
  useEffect(() => {
    if (!enabled) return
    const a = videoARef.current
    const b = videoBRef.current
    if (!a || !b) return

    let syncing = false
    const mirror = (from: HTMLVideoElement, to: HTMLVideoElement): void => {
      if (syncing) return
      syncing = true
      if (Math.abs(to.currentTime - from.currentTime) > 0.2) {
        to.currentTime = from.currentTime
      }
      if (from.paused && !to.paused) to.pause()
      if (!from.paused && to.paused) void to.play().catch(() => {})
      syncing = false
    }

    const onAEvent = (): void => mirror(a, b)
    const onBEvent = (): void => mirror(b, a)

    for (const evt of MIRRORED_EVENTS) {
      a.addEventListener(evt, onAEvent)
      b.addEventListener(evt, onBEvent)
    }
    return () => {
      for (const evt of MIRRORED_EVENTS) {
        a.removeEventListener(evt, onAEvent)
        b.removeEventListener(evt, onBEvent)
      }
    }
  }, [enabled, videoARef, videoBRef])
}
