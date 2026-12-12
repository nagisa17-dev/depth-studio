// computeUnits 값 -> 표시 라벨 매핑 — Header 배지와 SettingsPanel 드롭다운이 같은 문구를 쓰도록 공유한다.
import type { ComputeUnits } from '../../shared/protocol'

export const COMPUTE_UNITS_LABEL: Record<ComputeUnits, string> = {
  all: 'Auto',
  ane: 'Neural Engine',
  gpu: 'GPU',
  cpu: 'CPU'
}
