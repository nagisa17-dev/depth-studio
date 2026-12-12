// token-registry 단위 테스트 — F13. depthmedia:// 토큰이 "요청마다 새로 발급"(A8 회전) 원칙을 지키면서도
// 명시적으로 폐기되지 않는 한 계속 살아있는지, 폐기 후에는 즉시 조회 불가능해지는지 검증한다.
import { beforeEach, describe, expect, it } from 'vitest'
import { clearAllTokens, mintToken, resolveToken, revokeToken, tokenCount } from '../../src/main/token-registry'

describe('token-registry', () => {
  beforeEach(() => {
    clearAllTokens()
  })

  it('발급한 토큰으로 원래 경로를 조회할 수 있다', () => {
    const token = mintToken('/tmp/input.mp4')
    expect(resolveToken(token)).toBe('/tmp/input.mp4')
  })

  it('같은 경로라도 매 호출마다 새 토큰을 발급한다(A8 회전 — 캐시/재사용 금지)', () => {
    const first = mintToken('/tmp/output.mp4')
    const second = mintToken('/tmp/output.mp4')
    expect(first).not.toBe(second)
    expect(resolveToken(first)).toBe('/tmp/output.mp4')
    expect(resolveToken(second)).toBe('/tmp/output.mp4')
    expect(tokenCount()).toBe(2)
  })

  it('존재하지 않는 토큰은 undefined를 반환한다', () => {
    expect(resolveToken('no-such-token')).toBeUndefined()
  })

  it('폐기한 토큰은 더 이상 조회되지 않는다', () => {
    const token = mintToken('/tmp/input.mp4')
    revokeToken(token)
    expect(resolveToken(token)).toBeUndefined()
  })

  it('폐기는 다른 토큰에 영향을 주지 않는다', () => {
    const a = mintToken('/tmp/a.mp4')
    const b = mintToken('/tmp/b.mp4')
    revokeToken(a)
    expect(resolveToken(a)).toBeUndefined()
    expect(resolveToken(b)).toBe('/tmp/b.mp4')
  })

  it('null/undefined/미지 토큰을 폐기해도 예외를 던지지 않는다(no-op)', () => {
    expect(() => revokeToken(null)).not.toThrow()
    expect(() => revokeToken(undefined)).not.toThrow()
    expect(() => revokeToken('never-issued')).not.toThrow()
  })

  // F13이 고친 실제 버그: buildSnapshotPayload가 폴링될 때마다 이전 토큰을 폐기하지 않고 새로 발급만
  // 하면 Map이 무한히 자란다 — 아래는 그 "폐기 없이 반복 발급" 시나리오를 재현해 누수를 정량 확인한다.
  it('폐기 없이 반복 발급하면 토큰 수가 그만큼 계속 늘어난다(누수 재현 — 회귀 방지용)', () => {
    for (let i = 0; i < 5; i += 1) mintToken('/tmp/completed-output.mp4')
    expect(tokenCount()).toBe(5)
  })

  it('발급 전 폐기(회전 패턴)하면 토큰 수가 늘지 않는다', () => {
    let previous: string | null = null
    for (let i = 0; i < 5; i += 1) {
      revokeToken(previous)
      previous = mintToken('/tmp/completed-output.mp4')
    }
    expect(tokenCount()).toBe(1)
  })

  it('clearAllTokens는 모든 토큰을 한꺼번에 지운다', () => {
    const a = mintToken('/tmp/a.mp4')
    const b = mintToken('/tmp/b.mp4')
    clearAllTokens()
    expect(resolveToken(a)).toBeUndefined()
    expect(resolveToken(b)).toBeUndefined()
    expect(tokenCount()).toBe(0)
  })
})
