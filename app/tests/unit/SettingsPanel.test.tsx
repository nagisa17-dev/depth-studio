// @vitest-environment jsdom
// SettingsPanel의 Compute Units 드롭다운(라디오 그룹) 렌더링/상호작용 테스트 — Phase 2 통합으로 추가된
// 실제 동작 컨트롤(이전에는 정적 라벨이었음)을 검증한다.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { SettingsPanel } from '../../src/renderer/components/SettingsPanel'
import { createInitialAppState, type AppState } from '../../src/renderer/state/appReducer'
import type { ComputeUnits } from '../../src/shared/protocol'

afterEach(() => {
  cleanup()
})

function renderPanel(computeUnits: ComputeUnits = 'all'): { dispatch: ReturnType<typeof vi.fn>; state: AppState } {
  const dispatch = vi.fn()
  const state: AppState = {
    ...createInitialAppState(),
    settings: { ...createInitialAppState().settings, computeUnits }
  }
  render(<SettingsPanel state={state} dispatch={dispatch} />)
  // <details>는 기본 닫힘 상태다 — 실 브라우저에서 사용자가 "Advanced diagnostics"를 펼쳐야 보이는 영역이므로
  // 테스트에서도 명시적으로 열어 실제 사용 흐름과 같은 상태에서 단언한다.
  const details = document.querySelector('details.settings-advanced')
  if (details instanceof HTMLDetailsElement) details.open = true
  return { dispatch, state }
}

describe('SettingsPanel — Compute Units 드롭다운', () => {
  it('Advanced 안에 Auto/Neural Engine/GPU/CPU 4개 옵션이 렌더된다', () => {
    renderPanel()
    expect(screen.getByRole('radio', { name: 'Auto' })).toBeTruthy()
    expect(screen.getByRole('radio', { name: 'Neural Engine' })).toBeTruthy()
    expect(screen.getByRole('radio', { name: 'GPU' })).toBeTruthy()
    expect(screen.getByRole('radio', { name: 'CPU' })).toBeTruthy()
  })

  it.each([
    ['all', 'Auto'],
    ['ane', 'Neural Engine'],
    ['gpu', 'GPU'],
    ['cpu', 'CPU']
  ] as const)('state.settings.computeUnits=%s면 "%s" 라디오만 checked다', (computeUnits, label) => {
    renderPanel(computeUnits)
    const options = { Auto: 'all', 'Neural Engine': 'ane', GPU: 'gpu', CPU: 'cpu' } as const
    for (const [optionLabel] of Object.entries(options)) {
      const radio = screen.getByRole('radio', { name: optionLabel }) as HTMLInputElement
      expect(radio.checked).toBe(optionLabel === label)
    }
  })

  it('다른 옵션을 클릭하면 settings-changed 액션이 새 computeUnits로 정확히 1번 dispatch된다', () => {
    const { dispatch } = renderPanel('all')
    fireEvent.click(screen.getByRole('radio', { name: 'GPU' }))

    expect(dispatch).toHaveBeenCalledTimes(1)
    expect(dispatch).toHaveBeenCalledWith({ kind: 'settings-changed', settings: { computeUnits: 'gpu' } })
  })

  it('처리 중(busy) 상태에서는 라디오가 비활성화된다', () => {
    const dispatch = vi.fn()
    const state: AppState = { ...createInitialAppState(), engineState: 'processing' }
    render(<SettingsPanel state={state} dispatch={dispatch} />)
    const details = document.querySelector('details.settings-advanced')
    if (details instanceof HTMLDetailsElement) details.open = true

    expect((screen.getByRole('radio', { name: 'Auto' }) as HTMLInputElement).disabled).toBe(true)
  })

  it('MODEL 섹션에 번들 모델 이름이 정적으로 표시된다', () => {
    renderPanel()
    expect(screen.getByText('Depth Anything V2 Small F16 (번들됨)')).toBeTruthy()
  })
})

describe('SettingsPanel — 기존 라디오 그룹 회귀 확인 (원본/끄기 sentinel)', () => {
  it('출력 최대변에 "원본" 옵션이 있다', () => {
    renderPanel()
    expect(screen.getByRole('radio', { name: '원본' })).toBeTruthy()
  })

  it('Preview에 "끄기" 옵션이 있다', () => {
    renderPanel()
    expect(screen.getByRole('radio', { name: '끄기' })).toBeTruthy()
  })
})
