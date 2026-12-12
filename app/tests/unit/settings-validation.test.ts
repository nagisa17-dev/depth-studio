// mergeSettings 단위 테스트 — computeUnits 허용 집합 검증, smoothing 클램프, fps 고정, 기본값 채움
import { describe, expect, it } from 'vitest'
import { mergeSettings } from '../../src/main/settings-validation'
import { DEFAULT_JOB_SETTINGS } from '../../src/shared/protocol'

describe('mergeSettings', () => {
  it('입력이 없으면(undefined) 기본값을 그대로 돌려준다', () => {
    expect(mergeSettings(undefined)).toEqual(DEFAULT_JOB_SETTINGS)
  })

  it('객체가 아닌 입력(null/문자열/숫자)은 빈 값 취급해 기본값을 돌려준다', () => {
    expect(mergeSettings(null)).toEqual(DEFAULT_JOB_SETTINGS)
    expect(mergeSettings('not-an-object')).toEqual(DEFAULT_JOB_SETTINGS)
    expect(mergeSettings(42)).toEqual(DEFAULT_JOB_SETTINGS)
  })

  it.each(['all', 'ane', 'gpu', 'cpu'] as const)('computeUnits=%s는 그대로 통과한다', (computeUnits) => {
    expect(mergeSettings({ computeUnits }).computeUnits).toBe(computeUnits)
  })

  it('허용 집합 밖의 computeUnits는 기본값(all)으로 되돌린다', () => {
    expect(mergeSettings({ computeUnits: 'quantum' as never }).computeUnits).toBe('all')
  })

  it('computeUnits를 생략하면 기본값(all)이 채워진다', () => {
    expect(mergeSettings({ maxSide: 512 }).computeUnits).toBe('all')
  })

  it('fps는 입력값과 무관하게 항상 30으로 고정된다 (UI 고정 표시, depth_plan.md §7.2)', () => {
    expect(mergeSettings({ fps: 60 }).fps).toBe(30)
    expect(mergeSettings({}).fps).toBe(30)
  })

  it('maxSide=0(원본)과 previewFps=0(끄기) sentinel은 그대로 통과한다', () => {
    const merged = mergeSettings({ maxSide: 0, previewFps: 0 })
    expect(merged.maxSide).toBe(0)
    expect(merged.previewFps).toBe(0)
  })

  it('smoothing은 0~0.95 범위로 클램프한다', () => {
    expect(mergeSettings({ smoothing: -1 }).smoothing).toBe(0)
    expect(mergeSettings({ smoothing: 5 }).smoothing).toBe(0.95)
    expect(mergeSettings({ smoothing: 0.5 }).smoothing).toBe(0.5)
  })

  it('invert는 어떤 truthy/falsy 값이 와도 boolean으로 정규화된다', () => {
    expect(mergeSettings({ invert: true }).invert).toBe(true)
    expect(mergeSettings({ invert: false }).invert).toBe(false)
  })

  it('style/maxSide/previewFps는 유효 범위 내에서 그대로 통과한다', () => {
    const merged = mergeSettings({ style: 'inferno', maxSide: 1024, previewFps: 2 })
    expect(merged.style).toBe('inferno')
    expect(merged.maxSide).toBe(1024)
    expect(merged.previewFps).toBe(2)
  })

  it('일부 필드만 넘기면 나머지는 기본값으로 채워진다', () => {
    const merged = mergeSettings({ computeUnits: 'ane' })
    expect(merged).toEqual({ ...DEFAULT_JOB_SETTINGS, computeUnits: 'ane' })
  })

  // F10: smoothing이 NaN이면 기존 Math.min(0.95, Math.max(0, NaN))은 NaN을 그대로 전파해 clamp가
  // 무력화됐다(NaN이 그대로 엔진까지 새 나갈 뻔함) — 유한하지 않으면 기본값으로 되돌려야 한다.
  it.each([NaN, Infinity, -Infinity])('smoothing=%s(비유한)는 기본값으로 되돌린다', (smoothing) => {
    expect(mergeSettings({ smoothing }).smoothing).toBe(DEFAULT_JOB_SETTINGS.smoothing)
  })

  it('허용 집합 밖의 maxSide는 기본값으로 되돌린다', () => {
    expect(mergeSettings({ maxSide: 999 }).maxSide).toBe(DEFAULT_JOB_SETTINGS.maxSide)
    expect(mergeSettings({ maxSide: NaN }).maxSide).toBe(DEFAULT_JOB_SETTINGS.maxSide)
    expect(mergeSettings({ maxSide: '768' as never }).maxSide).toBe(DEFAULT_JOB_SETTINGS.maxSide)
  })

  it('허용 집합 밖의 style은 기본값으로 되돌린다', () => {
    expect(mergeSettings({ style: 'sepia' as never }).style).toBe(DEFAULT_JOB_SETTINGS.style)
    expect(mergeSettings({ style: 42 as never }).style).toBe(DEFAULT_JOB_SETTINGS.style)
  })

  it('허용 집합 밖의 previewFps는 기본값으로 되돌린다', () => {
    expect(mergeSettings({ previewFps: 30 }).previewFps).toBe(DEFAULT_JOB_SETTINGS.previewFps)
    expect(mergeSettings({ previewFps: NaN }).previewFps).toBe(DEFAULT_JOB_SETTINGS.previewFps)
  })
})
