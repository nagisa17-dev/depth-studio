// F3: 입력==출력 경로 검사를 문자열 비교(path.resolve)만으로 하면 심볼릭 링크·하드링크·(APFS 기본값인)
// 대소문자 비구분 파일시스템에서 "문자열은 다르지만 실제로 같은 파일"인 경우를 놓친다. 그 상태로 처리를
// 시작하면 AVAssetReader가 읽는 도중 AVAssetWriter/원자적 rename이 같은 파일을 덮어써 심각한 손상으로
// 이어질 수 있다. device+inode 쌍 비교가 POSIX에서 "진짜 같은 파일"의 정의다(경로 문자열/대소문자/링크
// 종류와 무관하게 성립한다).
import { realpathSync, statSync } from 'node:fs'

/** 심볼릭 링크까지 해소한 정규 경로. 대상이 없으면 예외를 던진다(호출부가 이미 존재를 검증했다고 가정). */
export function canonicalize(absolutePath: string): string {
  return realpathSync(absolutePath)
}

/** 두 경로가 실제로 같은 파일(같은 device+inode)을 가리키는지 확인한다 — 심볼릭 링크/하드링크/대소문자
 *  비구분 파일시스템(APFS 기본값)에서 문자열이 달라도 같은 파일인 경우까지 정확히 잡아낸다.
 *  둘 중 하나라도 아직 존재하지 않으면(예: 출력 파일이 아직 생성 전) 같은 파일일 수 없으므로 false. */
export function isSameFile(pathA: string, pathB: string): boolean {
  try {
    const statA = statSync(pathA)
    const statB = statSync(pathB)
    return statA.dev === statB.dev && statA.ino === statB.ino
  } catch {
    return false
  }
}
