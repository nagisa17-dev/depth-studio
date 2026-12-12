// Playwright Electron 실엔진 E2E — 실제 DepthEngineCLI(`ipc` 서브커맨드)로 fixtures/cfr24.mp4를 처리해
// 완료·preview·output-verify까지 검증한다. mock-engine.cjs 기반 스모크(smoke.spec.ts)와는 별도 파일이며
// 그 테스트를 대체하지 않는다. 이 테스트는 native/ 릴리즈 빌드가 있어야 하고, 없으면 명확히 skip한다.
import { execFile } from 'node:child_process'
import { existsSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { promisify } from 'node:util'
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'

const execFileAsync = promisify(execFile)

const APP_ROOT = path.resolve(__dirname, '..', '..')
const REPO_ROOT = path.resolve(APP_ROOT, '..')
const NATIVE_RELEASE_DIR = path.join(REPO_ROOT, 'native/DepthEngine/.build/release')
const REAL_ENGINE_PATH = path.join(NATIVE_RELEASE_DIR, 'DepthEngineCLI')
const OUTPUT_VERIFY_PATH = path.join(NATIVE_RELEASE_DIR, 'output-verify')
const FIXTURE_PATH = path.join(REPO_ROOT, 'fixtures/cfr24.mp4')

const missing = [
  !existsSync(REAL_ENGINE_PATH) ? `엔진 바이너리 없음: ${REAL_ENGINE_PATH}` : null,
  !existsSync(OUTPUT_VERIFY_PATH) ? `output-verify 바이너리 없음: ${OUTPUT_VERIFY_PATH}` : null,
  !existsSync(FIXTURE_PATH) ? `픽스처 없음: ${FIXTURE_PATH}` : null
].filter((line): line is string => line !== null)

test.describe('depth-studio 실엔진 E2E', () => {
  test.skip(missing.length > 0, `native/ 릴리즈 빌드가 준비되지 않아 건너뜁니다 — ${missing.join(', ')} (scripts/build-native.sh 실행 후 재시도)`)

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

  test('실엔진으로 cfr24.mp4를 처리해 완료 + preview + output-verify(30fps/150프레임)까지 통과한다', async () => {
    test.setTimeout(90_000) // "complete 대기 60s" + 앱 기동/종료 여유

    workDir = mkdtempSync(path.join(tmpdir(), 'depth-studio-real-e2e-'))
    const outputPath = path.join(workDir, 'cfr24.depth.mp4')

    electronApp = await electron.launch({
      args: [APP_ROOT],
      env: {
        ...process.env,
        DEPTH_ENGINE_PATH: REAL_ENGINE_PATH,
        DEPTH_TEST: '1'
      }
    })

    // 변수명을 page로 둔다 — evaluate 콜백 안의 window는 Playwright가 소스를 그대로 렌더러(브라우저)
    // 컨텍스트에 넘겨 실행하는 "진짜 DOM window"이며, 이 바깥 스코프의 Page 객체와는 완전히 별개다.
    const page: Page = await electronApp.firstWindow()
    await page.waitForLoadState('domcontentloaded')
    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible({ timeout: 15000 })

    await page.evaluate(
      ([inPath, outPath]) => {
        const hook = window.__DEPTH_STUDIO_TEST__
        if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다 (DEPTH_TEST=1 preload 노출 실패?)')
        return hook.triggerStart(inPath, outPath, { previewFps: 5 })
      },
      [FIXTURE_PATH, outputPath]
    )

    // complete까지 대기 (최대 60s) — "Finder에서 보기" 버튼은 engineState==='complete'일 때만 렌더된다.
    // 실측(수동 검증)으로는 cfr24.mp4(5s, 24fps) 처리에 약 3~4초가 걸렸다 — 60s는 충분한 여유.
    await expect(page.getByRole('button', { name: 'Finder에서 보기' })).toBeVisible({ timeout: 60_000 })

    // job 도중 preview가 최소 1장 도착했는지 확인 — DOM의 <img>는 complete 전환과 동시에 사라지므로
    // (완료 <video>로 교체) 여기서는 reducer가 job 동안 절대 지우지 않는 durable snapshot으로 확인한다.
    const debugSnapshot = await page.evaluate(() => window.__DEPTH_STUDIO_TEST__?.getDebugSnapshot())
    expect(debugSnapshot?.engineState).toBe('complete')
    expect(debugSnapshot?.previewReceived).toBe(true)
    expect(debugSnapshot?.lastInferenceFps).not.toBeNull()
    expect(debugSnapshot?.lastInferenceFps ?? 0).toBeGreaterThan(0)

    // 추론 FPS 텍스트도 실제로 화면에 숫자로 표시되는지 확인 — 상태바는 complete 이후에도 마지막 progress를
    // 계속 보여주므로(reducer가 지우지 않음) 여기서 확인해도 경합이 없다.
    const statsText = await page.locator('.status-bar__stats').innerText()
    const fpsMatch = /추론 FPS\s*([\d.]+)/.exec(statsText)
    expect(fpsMatch).not.toBeNull()
    expect(Number(fpsMatch?.[1])).toBeGreaterThan(0)

    // 출력 파일 존재 확인
    expect(existsSync(outputPath)).toBe(true)

    // output-verify <output> --fps 30 --expected-frames 150 — exit 0을 assert한다(promisify(execFile)는
    // 비정상 종료 시 reject하므로, 여기까지 예외 없이 도달하면 그 자체가 exit 0 증명이다).
    try {
      const { stdout } = await execFileAsync(OUTPUT_VERIFY_PATH, [outputPath, '--fps', '30', '--expected-frames', '150'])
      expect(stdout).toContain('PASS')
    } catch (err) {
      const execErr = err as { code?: number; stdout?: string; stderr?: string }
      throw new Error(
        `output-verify 실패 (exit ${execErr.code ?? '?'}):\nstdout: ${execErr.stdout ?? ''}\nstderr: ${execErr.stderr ?? ''}`
      )
    }

    await electronApp.close()
    electronApp = undefined
  })
})
