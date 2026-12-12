// F13: depthmedia:// 토큰 발급/조회/폐기를 전담하는 레지스트리 — media-protocol.ts와 main/index.ts가 공유한다.
// 토큰은 "요청마다 새로 발급"(A8 — 회전) 원칙을 유지한다. 다만 이전 토큰을 명시적으로 폐기(revoke)하지
// 않으면 Map이 세션 내내(재선택·완료 스냅숏 재폴링마다) 무한히 자란다 — buildSnapshotPayload가 폴링될 때마다
// 새 토큰을 발급하면서 이전 토큰을 지우지 않던 것이 바로 이 누수였다. 발급/조회/폐기를 한 곳에서 관리해
// 호출부가 "새로 발급하기 전에 이전 것을 폐기" 시점을 놓치지 않게 한다.
import { randomUUID } from 'node:crypto'

const tokenToPath = new Map<string, string>()

/** 절대경로에 대한 새 1회성 토큰을 발급한다(항상 새 토큰 — 재사용하지 않음, A8). 호출부는 사전에 경로를 검증한 상태여야 한다. */
export function mintToken(absolutePath: string): string {
  const token = randomUUID()
  tokenToPath.set(token, absolutePath)
  return token
}

export function resolveToken(token: string): string | undefined {
  return tokenToPath.get(token)
}

/** 더 이상 유효하지 않은 토큰을 명시적으로 폐기한다 — 없거나 null/undefined면 no-op. */
export function revokeToken(token: string | null | undefined): void {
  if (!token) return
  tokenToPath.delete(token)
}

/** 세션 종료 등에서 모든 토큰을 한꺼번에 폐기한다. */
export function clearAllTokens(): void {
  tokenToPath.clear()
}

/** 진단/테스트용 — 현재 살아있는 토큰 수(누수 회귀 테스트에 쓴다). */
export function tokenCount(): number {
  return tokenToPath.size
}
