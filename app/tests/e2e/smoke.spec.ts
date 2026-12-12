// Playwright Electron 스모크 테스트 — idle UI -> __TEST__ 훅으로 start 구동 -> 진행 UI -> 완료 -> 정리 (electron_architecture.md §6)
// mock 엔진(../mock-engine.cjs)을 DEPTH_ENGINE_PATH로 지정해 실행한다 — 실엔진 대상 검증은 real-engine.spec.ts가
// 별도로 맡는다(둘 다 유지). __TEST__ 훅은 DEPTH_TEST=1일 때만 preload가 노출한다.
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'

const APP_ROOT = path.resolve(__dirname, '..', '..')
const MOCK_ENGINE_PATH = path.resolve(__dirname, '..', 'mock-engine.cjs')

function isProcessAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

async function waitUntil(predicate: () => boolean, timeoutMs: number, intervalMs = 50): Promise<void> {
  const deadline = Date.now() + timeoutMs
  for (;;) {
    if (predicate()) return
    if (Date.now() >= deadline) {
      throw new Error(`waitUntil timed out after ${timeoutMs}ms`)
    }
    await new Promise((resolve) => setTimeout(resolve, intervalMs))
  }
}

test.describe('depth-studio 스모크', () => {
  let electronApp: ElectronApplication | undefined
  let workDir: string | undefined

  test.afterEach(async () => {
    if (electronApp) {
      await electronApp.close().catch(() => {})
      electronApp = undefined
    }
    if (workDir) {
      rmSync(workDir, { recursive: true, force: true })
      workDir = undefined
    }
  })

  test('mock 엔진으로 idle -> 진행 -> 완료 -> 정리 종료까지 전 구간이 동작한다', async () => {
    if (!existsSync(MOCK_ENGINE_PATH)) {
      throw new Error(`mock-engine.cjs를 찾을 수 없습니다: ${MOCK_ENGINE_PATH}`)
    }

    workDir = mkdtempSync(path.join(tmpdir(), 'depth-studio-e2e-'))
    const inputPath = path.join(workDir, 'fake-input.mp4')
    const outputPath = path.join(workDir, 'fake-output.mp4')
    const pidFile = path.join(workDir, 'mock-engine.pid')
    writeFileSync(inputPath, 'mock 엔진은 바이트를 실제로 읽지 않는다 — 경로 존재만 검증됨')

    electronApp = await electron.launch({
      args: [APP_ROOT],
      env: {
        ...process.env,
        DEPTH_ENGINE_PATH: MOCK_ENGINE_PATH,
        DEPTH_TEST: '1',
        MOCK_ENGINE_PID_FILE: pidFile
      }
    })

    const page: Page = await electronApp.firstWindow()
    await page.waitForLoadState('domcontentloaded')

    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible({ timeout: 15000 })

    // idle UI: 입력/출력을 아직 아무것도 선택하지 않았으므로 Start는 비활성 상태여야 한다.
    const startButton = page.getByRole('button', { name: '▶ Start' })
    await expect(startButton).toBeVisible()
    await expect(startButton).toBeDisabled()

    // __TEST__ 훅으로 곧장 start 파이프라인을 구동한다 (네이티브 파일 대화상자/probe 왕복 우회).
    // 이 콜백은 Playwright가 소스를 그대로 브라우저(렌더러) 컨텍스트에 넘겨 실행한다 — 거기서 window는
    // 실제 DOM window다(바깥 스코프의 Playwright `page` 변수와는 완전히 별개 — 그래서 변수명을 page로 둔다).
    await page.evaluate(([inPath, outPath]) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다 (DEPTH_TEST=1 preload 노출 실패?)')
      return hook.triggerStart(inPath, outPath)
    }, [inputPath, outputPath])

    // mock 엔진이 실제로 spawn되어 PID 파일을 남길 때까지 대기 — EngineSupervisor가 실제 프로세스를 띄웠다는 증거.
    await waitUntil(() => existsSync(pidFile), 10000)
    const mockPid = Number(readFileSync(pidFile, 'utf8').trim())
    expect(Number.isInteger(mockPid) && mockPid > 0).toBe(true)
    expect(isProcessAlive(mockPid)).toBe(true)

    // 진행 UI 확인 — progress bar value > 0
    const progressBar = page.getByRole('progressbar', { name: '전체 진행률' })
    await expect(progressBar).toBeVisible({ timeout: 10000 })
    await expect
      .poll(async () => Number(await progressBar.getAttribute('aria-valuenow')), { timeout: 10000 })
      .toBeGreaterThan(0)

    // 추론 FPS 텍스트 확인 (mock 엔진이 fake inferenceFps를 담아 보낸 progress 이벤트가 반영됨)
    await expect(page.getByText(/추론 FPS/)).toBeVisible()
    await expect
      .poll(
        async () => {
          const text = await page.locator('.status-bar__stats').innerText()
          const match = /추론 FPS\s*([\d.]+)/.exec(text)
          return match ? Number(match[1]) : 0
        },
        { timeout: 10000 }
      )
      .toBeGreaterThan(0)

    // complete 상태까지 대기 — OUTPUT 열의 "Finder에서 보기" 버튼은 engineState==='complete'일 때만 렌더된다.
    await expect(page.getByRole('button', { name: 'Finder에서 보기' })).toBeVisible({ timeout: 10000 })

    // 정상 종료: app.close() -> Electron main의 app.quit() -> before-quit -> engine.shutdown()
    // (shutdown 커맨드 -> mock 엔진 exit(0)) 이 전부 끝난 뒤에야 close()가 resolve된다.
    await electronApp.close()
    electronApp = undefined

    await waitUntil(() => !isProcessAlive(mockPid), 5000)
    expect(isProcessAlive(mockPid)).toBe(false)
  })
})
