// 헤더 — 제품명, 상태 배지, 가속 장치 표시, 입력/출력 동시 재생 토글 (depth_plan.md §7.1)
import type { ComputeUnits } from '../../shared/protocol'
import { COMPUTE_UNITS_LABEL } from '../state/computeUnitsLabel'

interface HeaderProps {
  syncPlayback: boolean
  onToggleSyncPlayback: () => void
  computeUnits: ComputeUnits
}

export function Header({ syncPlayback, onToggleSyncPlayback, computeUnits }: HeaderProps) {
  return (
    <header className="app-header">
      <div className="app-header__title">
        <span className="app-header__product-name">Depth Anything Video Studio</span>
        <span className="badge" title="입력 파일이 외부로 전송되지 않습니다">
          LOCAL ONLY
        </span>
        <span className="badge" title="Apple Core ML로 온디바이스 추론합니다">
          CORE ML
        </span>
        <span className="badge" title="네트워크 연결 없이 동작합니다">
          OFFLINE READY
        </span>
      </div>
      <div className="app-header__controls">
        {/* 실제로 가동 "중"인 compute unit을 엔진이 이벤트로 보고하지는 않는다(프로토콜에 필드 없음) —
            대신 사용자가 MODEL > Advanced에서 고른 설정값을 그대로 반영한다(가짜 원격측정 금지). */}
        <span className="app-header__accel" aria-label="현재 가속 장치 설정">
          가속 장치: <strong>{COMPUTE_UNITS_LABEL[computeUnits]}</strong>
        </span>
        <label className="app-header__sync-toggle">
          <input
            type="checkbox"
            checked={syncPlayback}
            onChange={onToggleSyncPlayback}
            aria-label="입력/출력 동시 재생"
          />
          입력/출력 동시 재생
        </label>
      </div>
    </header>
  )
}
