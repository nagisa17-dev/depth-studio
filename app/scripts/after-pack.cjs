#!/usr/bin/env node
// electron-builder afterPack 훅 — extraResources로 복사된 엔진 실행 파일의 실행 비트(0755)를 강제한다.
// electron-builder가 파일을 복사(특히 rename을 동반하는 extraResources 항목)하면서 실행 비트를 지우는
// 경우가 보고되어 있어, 여기서 명시적으로 다시 확인/부여한다(electron-builder.yml 참고).
'use strict'

const fs = require('node:fs')
const path = require('node:path')

/** @param {{ appOutDir: string, electronPlatformName: string }} context */
module.exports = async function afterPack(context) {
  if (context.electronPlatformName !== 'darwin') {
    return
  }

  const entries = fs.readdirSync(context.appOutDir)
  const appDirName = entries.find((name) => name.endsWith('.app'))
  if (!appDirName) {
    throw new Error(`afterPack: appOutDir(${context.appOutDir})에서 .app 번들을 찾을 수 없습니다.`)
  }

  const enginePath = path.join(context.appOutDir, appDirName, 'Contents', 'Resources', 'engine', 'depth-engine')
  if (!fs.existsSync(enginePath)) {
    throw new Error(`afterPack: 엔진 실행 파일이 예상 경로에 없습니다: ${enginePath}`)
  }

  const before = (fs.statSync(enginePath).mode & 0o777).toString(8)
  fs.chmodSync(enginePath, 0o755)
  const after = (fs.statSync(enginePath).mode & 0o777).toString(8)
  // eslint 없음 — 빌드 로그에 직접 남기는 용도의 의도된 console.log.
  console.log(`[after-pack] 엔진 실행 비트 확인/보정: ${enginePath} (${before} -> ${after})`)
}
