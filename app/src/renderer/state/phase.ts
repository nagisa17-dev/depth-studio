// progress.phase(엔진이 보내는 자유 문자열) -> FSM 이벤트/한국어 라벨 매핑
// 엔진(Phase 2)이 아직 최종 확정되지 않아 phase 어휘를 열린 문자열로 취급하고, 모르는 값은 processing 버킷과
// 원문 그대로의 라벨로 안전하게 폴백한다.
import type { FsmEvent } from './fsm'

export function phaseToFsmEvent(phase: string): FsmEvent {
  if (phase === 'finalizing') return 'PROGRESS_FINALIZING'
  if (phase === 'verifying') return 'PROGRESS_VERIFYING'
  return 'PROGRESS_PROCESSING'
}

const PHASE_LABEL_KO: Record<string, string> = {
  idle: '대기',
  probing: '준비',
  'starting-engine': '엔진 시작',
  'warming-model': '모델 로딩',
  decoding: '디코딩',
  inference: '추론',
  processing: '처리',
  encoding: '인코딩',
  finalizing: '마무리',
  verifying: '검증',
  complete: '완료'
}

export function phaseLabelKo(phase: string): string {
  return PHASE_LABEL_KO[phase] ?? phase
}
