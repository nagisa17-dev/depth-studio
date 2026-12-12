// HTTP Range 헤더 파서 — Electron에 의존하지 않는 순수 함수(단위 테스트를 plain Node/Vitest에서 돌리기 위해 분리)
export interface ByteRange {
  start: number
  end: number // inclusive
}

/**
 * HTTP Range 헤더(`bytes=...`)를 파싱한다.
 * 지원 형태: `bytes=N-`(N부터 끝까지), `bytes=N-M`(포함 범위), `bytes=-N`(끝에서 N바이트).
 * 파싱 불가/범위를 벗어난(unsatisfiable) 값은 null을 반환한다 — 호출부는 null이면 전체 응답(200)으로 처리한다.
 */
export function parseRangeHeader(headerValue: string | null | undefined, fileSize: number): ByteRange | null {
  if (!headerValue || fileSize <= 0) return null

  const match = /^bytes=(\d*)-(\d*)$/.exec(headerValue.trim())
  if (!match) return null

  const [, startText, endText] = match
  if (startText === '' && endText === '') return null

  let start: number
  let end: number

  if (startText === '') {
    // 접미사 범위: 끝에서 N바이트
    const suffixLength = Number(endText)
    if (!Number.isFinite(suffixLength) || suffixLength <= 0) return null
    start = Math.max(0, fileSize - suffixLength)
    end = fileSize - 1
  } else {
    start = Number(startText)
    end = endText === '' ? fileSize - 1 : Number(endText)
  }

  if (!Number.isInteger(start) || !Number.isInteger(end)) return null
  if (start < 0 || end < start) return null
  if (start >= fileSize) return null // unsatisfiable

  end = Math.min(end, fileSize - 1)
  return { start, end }
}
