// 하단 상태바 — 진행률/단계/프레임 수/추론 FPS/출력 FPS/elapsed·ETA/접을 수 있는 로그 (depth_plan.md §7.3)
import { useEffect, useState } from 'react'
import { isJobActive } from '../state/fsm'
import { phaseLabelKo } from '../state/phase'
import type { AppAction, AppState } from '../state/appReducer'

function formatSeconds(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '-'
  const total = Math.round(seconds)
  const m = Math.floor(total / 60)
  const s = total % 60
  return `${m}:${s.toString().padStart(2, '0')}`
}

/** job이 활성인 동안만 주기적으로 리렌더를 트리거해 elapsed 표시를 살아있게 한다(프로토콜에 live elapsed 필드가 없음). */
function useNowTick(active: boolean, intervalMs = 500): number {
  const [now, setNow] = useState<number>(() => Date.now())
  useEffect(() => {
    if (!active) return
    const id = setInterval(() => setNow(Date.now()), intervalMs)
    return () => clearInterval(id)
  }, [active, intervalMs])
  return now
}

interface StatusBarProps {
  state: AppState
  dispatch: (action: AppAction) => void
}

export function StatusBar({ state, dispatch }: StatusBarProps) {
  const jobActive = isJobActive(state.engineState)
  const now = useNowTick(jobActive)

  const progress = state.progress
  // F8: total/outputCompleted는 출력 프레임 도메인 값이다 — 진행률 바는 출력 기준으로 계산한다.
  const percent = progress && progress.total > 0 ? Math.round((progress.outputCompleted / progress.total) * 100) : 0
  const phaseText = progress ? phaseLabelKo(progress.phase) : phaseLabelKo(state.engineState)

  const elapsedSeconds = state.jobStartedAt
    ? Math.max(0, (now - state.jobStartedAt) / 1000)
    : (state.completedStats?.elapsedSeconds ?? 0)

  // F8: outputCompleted는 엔진이 실시간으로 보고하는 정확한 출력 프레임 수(추정 아님) — 완료 전에는
  // 진행 중 표시, 완료 후에는 최종 completedStats를 우선한다.
  const outputFramesText = state.completedStats
    ? String(state.completedStats.outputFrames)
    : progress
      ? String(progress.outputCompleted)
      : '-'

  return (
    <footer className="status-bar">
      <div className="status-bar__row">
        <div
          className="progress-bar"
          role="progressbar"
          aria-valuenow={percent}
          aria-valuemin={0}
          aria-valuemax={100}
          aria-label="전체 진행률"
        >
          <div className="progress-bar__fill" style={{ width: `${percent}%` }} />
        </div>
        <span className="status-bar__phase">
          {phaseText} · {percent}%
        </span>
      </div>

      <dl className="status-bar__stats">
        <div>
          <dt>고유 프레임</dt>
          <dd>{progress?.uniqueCompleted ?? state.completedStats?.uniqueFramesInferred ?? 0}</dd>
        </div>
        <div>
          <dt>출력 프레임</dt>
          <dd>{outputFramesText}</dd>
        </div>
        <div>
          <dt>추론 FPS</dt>
          <dd>{progress ? progress.inferenceFps.toFixed(1) : '-'}</dd>
        </div>
        <div>
          <dt>출력 FPS</dt>
          <dd>30</dd>
        </div>
        <div>
          <dt>경과</dt>
          <dd>{formatSeconds(elapsedSeconds)}</dd>
        </div>
        <div>
          <dt>ETA</dt>
          <dd>{progress ? formatSeconds(progress.etaSeconds) : '-'}</dd>
        </div>
      </dl>

      {state.error && (
        <p className="status-bar__error" role="alert">
          {state.error.message} — {state.error.recovery}
        </p>
      )}

      <div className="status-bar__log">
        <button
          type="button"
          className="button button--link"
          onClick={() => dispatch({ kind: 'toggle-log-panel' })}
          aria-expanded={state.logPanelOpen}
          aria-controls="log-panel"
        >
          {state.logPanelOpen ? '로그 접기 ▲' : '로그 펼치기 ▼'}
        </button>
        {state.logPanelOpen && (
          <ul id="log-panel" className="log-panel" aria-label="처리 로그">
            {state.logs.length === 0 && <li className="log-panel__empty">로그가 없습니다.</li>}
            {state.logs.map((line) => (
              <li key={line.id} className={`log-panel__line log-panel__line--${line.level}`}>
                {line.message}
              </li>
            ))}
          </ul>
        )}
      </div>
    </footer>
  )
}
