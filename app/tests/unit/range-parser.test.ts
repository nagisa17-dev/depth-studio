// Range 헤더 파서 단위 테스트 — bytes=0-, bytes=100-200, invalid -> 전체 응답(null)
import { describe, expect, it } from 'vitest'
import { parseRangeHeader } from '../../src/main/range-parser'

const FILE_SIZE = 1000

describe('parseRangeHeader', () => {
  it('bytes=0- : 처음부터 끝까지', () => {
    expect(parseRangeHeader('bytes=0-', FILE_SIZE)).toEqual({ start: 0, end: 999 })
  })

  it('bytes=100-200 : 포함 범위', () => {
    expect(parseRangeHeader('bytes=100-200', FILE_SIZE)).toEqual({ start: 100, end: 200 })
  })

  it('bytes=-500 : 접미사 범위(끝에서 500바이트)', () => {
    expect(parseRangeHeader('bytes=-500', FILE_SIZE)).toEqual({ start: 500, end: 999 })
  })

  it('bytes=999- : 마지막 1바이트', () => {
    expect(parseRangeHeader('bytes=999-', FILE_SIZE)).toEqual({ start: 999, end: 999 })
  })

  it('요청 없음(null) -> 전체 응답', () => {
    expect(parseRangeHeader(null, FILE_SIZE)).toBeNull()
  })

  it('요청 없음(undefined) -> 전체 응답', () => {
    expect(parseRangeHeader(undefined, FILE_SIZE)).toBeNull()
  })

  it('빈 문자열 -> 전체 응답', () => {
    expect(parseRangeHeader('', FILE_SIZE)).toBeNull()
  })

  it('형식이 아예 잘못됨("invalid") -> 전체 응답', () => {
    expect(parseRangeHeader('invalid', FILE_SIZE)).toBeNull()
  })

  it('bytes= 만 있고 범위 없음 -> 전체 응답', () => {
    expect(parseRangeHeader('bytes=-', FILE_SIZE)).toBeNull()
  })

  it('bytes 대신 다른 단위 -> 전체 응답', () => {
    expect(parseRangeHeader('items=0-5', FILE_SIZE)).toBeNull()
  })

  it('start > end (역행) -> 전체 응답', () => {
    expect(parseRangeHeader('bytes=200-100', FILE_SIZE)).toBeNull()
  })

  it('start가 파일 크기 이상(unsatisfiable) -> 전체 응답', () => {
    expect(parseRangeHeader('bytes=1000-2000', FILE_SIZE)).toBeNull()
  })

  it('end가 파일 크기를 넘으면 파일 끝으로 잘라낸다', () => {
    expect(parseRangeHeader('bytes=900-5000', FILE_SIZE)).toEqual({ start: 900, end: 999 })
  })

  it('음수 접미사 길이는 무시된다', () => {
    expect(parseRangeHeader('bytes=-0', FILE_SIZE)).toBeNull()
  })

  it('파일 크기가 0이면 항상 전체 응답 취급', () => {
    expect(parseRangeHeader('bytes=0-', 0)).toBeNull()
  })

  it('앞뒤 공백은 허용한다', () => {
    expect(parseRangeHeader('  bytes=0-99  ', FILE_SIZE)).toEqual({ start: 0, end: 99 })
  })
})
