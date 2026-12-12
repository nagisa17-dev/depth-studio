// path-identity 단위 테스트 — F3. 실제 임시 파일/심볼릭 링크/하드링크로 검증한다(mock 없음 — 이 검사의
// 핵심이 바로 "OS/파일시스템이 실제로 같은 파일이라고 보는가"이므로 fs를 우회하면 의미가 없다).
import { existsSync, mkdtempSync, linkSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { canonicalize, isSameFile } from '../../src/main/path-identity'

describe('path-identity', () => {
  let dir: string

  beforeEach(() => {
    dir = mkdtempSync(path.join(tmpdir(), 'depth-studio-path-identity-'))
  })

  afterEach(() => {
    rmSync(dir, { recursive: true, force: true })
  })

  it('같은 경로 문자열이면 같은 파일이다', () => {
    const filePath = path.join(dir, 'a.mp4')
    writeFileSync(filePath, 'content-a')
    expect(isSameFile(filePath, filePath)).toBe(true)
  })

  it('서로 다른 두 실제 파일은 같은 파일이 아니다', () => {
    const a = path.join(dir, 'a.mp4')
    const b = path.join(dir, 'b.mp4')
    writeFileSync(a, 'content-a')
    writeFileSync(b, 'content-b')
    expect(isSameFile(a, b)).toBe(false)
  })

  it('심볼릭 링크는 원본과 같은 파일로 인식한다', () => {
    const original = path.join(dir, 'original.mp4')
    const link = path.join(dir, 'link.mp4')
    writeFileSync(original, 'content')
    symlinkSync(original, link)
    expect(isSameFile(original, link)).toBe(true)
  })

  it('하드링크는 원본과 같은 파일로 인식한다', () => {
    const original = path.join(dir, 'original.mp4')
    const hardlink = path.join(dir, 'hardlink.mp4')
    writeFileSync(original, 'content')
    linkSync(original, hardlink)
    expect(isSameFile(original, hardlink)).toBe(true)
  })

  it('출력 경로가 아직 존재하지 않으면 예외 없이 false를 반환한다', () => {
    const existing = path.join(dir, 'existing.mp4')
    const notYetCreated = path.join(dir, 'not-yet-created.mp4')
    writeFileSync(existing, 'content')
    expect(existsSync(notYetCreated)).toBe(false)
    expect(isSameFile(existing, notYetCreated)).toBe(false)
  })

  it('둘 다 존재하지 않으면 예외 없이 false를 반환한다', () => {
    const a = path.join(dir, 'missing-a.mp4')
    const b = path.join(dir, 'missing-b.mp4')
    expect(isSameFile(a, b)).toBe(false)
  })

  // APFS(이 프로젝트의 유일한 대상 플랫폼인 macOS 기본 파일시스템)는 대소문자를 구분하지 않는다 —
  // CLAUDE.md 루트 지침 §16에서도 명시. 대소문자만 다른 두 경로 문자열이 실제로는 같은 파일을 가리킬 때
  // path.resolve 문자열 비교로는 놓치지만 device+inode 비교는 잡아낸다.
  const upperCasePath = () => path.join(dir, 'CaseTest.mp4')
  const isCaseInsensitiveFs = (() => {
    try {
      const lower = path.join(mkdtempSync(path.join(tmpdir(), 'depth-studio-case-probe-')), 'probe.txt')
      writeFileSync(lower, 'x')
      return existsSync(lower.toUpperCase())
    } catch {
      return false
    }
  })()

  it.skipIf(!isCaseInsensitiveFs)('대소문자만 다른 경로도 실제로는 같은 파일이면 같은 파일로 인식한다(APFS)', () => {
    const lower = path.join(dir, 'casetest.mp4')
    writeFileSync(lower, 'content')
    expect(isSameFile(lower, upperCasePath())).toBe(true)
    // 참고용 — path.resolve만으로는 이 케이스를 놓친다는 것 자체가 F3의 동기다.
    expect(path.resolve(lower)).not.toBe(path.resolve(upperCasePath()))
  })

  it('canonicalize는 심볼릭 링크를 실제 경로로 해소한다', () => {
    const original = path.join(dir, 'original.mp4')
    const link = path.join(dir, 'link.mp4')
    writeFileSync(original, 'content')
    symlinkSync(original, link)
    expect(canonicalize(link)).toBe(canonicalize(original))
  })
})
