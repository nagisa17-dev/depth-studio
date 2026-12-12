// Playwright Electron 실엔진 E2E — F1/L-014 회귀 방지 전용. real-engine.spec.ts와 달리 __TEST__.triggerStart
// (SELECT_INPUT/PROBE_OK/START 로컬 전이를 합성해 FSM을 starting-engine까지 동기적으로 밀어 넣은 뒤 start만
// IPC로 보내는 지름길)를 쓰지 않는다 — 그 지름길은 실제로는 probe를 왕복하지 않으므로 "엔진이 probe 시점에
// spawn되어 수명 전체에 1회만 ready를 보낸다"는 실사용 타이밍을 재현하지 못했고, 그 타이밍에 의존하는 버그
// (F1 — starting-engine/warming-model이 ENGINE_READY만 기다리다 실사용에서 영원히 멈춤)를 기존 E2E 스위트가
// 전혀 잡지 못하게 만든 원인이었다(L-014: "테스트 훅이 실사용 수명주기를 우회하면 통합 버그를 테스트가
// 정답으로 고정한다"). 이 스펙은 __TEST__.selectInputForTest/startForTest(네이티브 대화상자만 건너뛰고
// 나머지는 실제 버튼 클릭과 완전히 같은 코드 경로)로 그 실제 수명주기를 그대로 구동해, FSM이 진짜로 idle ->
// probing(진짜 probe 왕복, 이 시점에 엔진이 진짜로 spawn+ready) -> ready -> starting-engine -> ... -> complete
// 까지 도달하는지 증명한다.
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

test.describe('depth-studio 실사용 수명주기 E2E (F1/L-014 회귀 방지)', () => {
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

  test('실제 probe-시점 spawn 경로로 선택→시작해도 starting-engine에 멈추지 않고 완료까지 간다', async () => {
    test.setTimeout(90_000)

    workDir = mkdtempSync(path.join(tmpdir(), 'depth-studio-real-flow-e2e-'))
    const outputPath = path.join(workDir, 'cfr24.depth.mp4')

    electronApp = await electron.launch({
      args: [APP_ROOT],
      env: {
        ...process.env,
        DEPTH_ENGINE_PATH: REAL_ENGINE_PATH,
        DEPTH_TEST: '1'
      }
    })

    const page: Page = await electronApp.firstWindow()
    await page.waitForLoadState('domcontentloaded')
    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible({ timeout: 15000 })

    // 1단계: 실제 selectAndProbe 경로 — 이 호출 안에서 엔진이 진짜로 spawn되고 probe 커맨드가 왕복한다
    // (real-engine.spec.ts의 triggerStart는 이 단계 자체를 건너뛰었다). 완료되면 FSM은 'ready'여야 한다.
    await page.evaluate((inPath) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다 (테스트 빌드로 빌드되었는지 확인하세요 — DEPTH_TEST_BUILD=1 npm run build)')
      return hook.selectInputForTest(inPath)
    }, FIXTURE_PATH)

    const afterProbe = await page.evaluate(() => window.__DEPTH_STUDIO_TEST__?.getDebugSnapshot())
    expect(afterProbe?.engineState, 'probe 성공 후 FSM은 ready여야 함 — 엔진이 이미 이 시점에 spawn+ready를 마쳤다').toBe('ready')

    // 메타데이터 표시도 실제로 probe 응답(F9 requestId 매칭 경로)에서 왔는지 DOM으로 확인.
    await expect(page.locator('.metadata-list')).toBeVisible({ timeout: 5000 })

    // 2단계: 실제 selectOutput + Start 경로. F1 버그가 남아있었다면 여기서 engineState가 'starting-engine'에
    // 영원히 멈춰(다음 ready가 다시 오지 않으므로) 아래 "Finder에서 보기" 대기가 타임아웃으로 실패했을 것이다.
    await page.evaluate((outPath) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다')
      return hook.startForTest(outPath, { previewFps: 5 })
    }, outputPath)

    await expect(page.getByRole('button', { name: 'Finder에서 보기' })).toBeVisible({ timeout: 60_000 })

    const debugSnapshot = await page.evaluate(() => window.__DEPTH_STUDIO_TEST__?.getDebugSnapshot())
    expect(debugSnapshot?.engineState).toBe('complete')
    expect(debugSnapshot?.previewReceived).toBe(true)
    expect(debugSnapshot?.lastInferenceFps ?? 0).toBeGreaterThan(0)

    expect(existsSync(outputPath)).toBe(true)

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

  test('probe 실패 후에도 잠기지 않고 곧바로 재선택해 정상 완료까지 갈 수 있다', async () => {
    test.setTimeout(60_000)

    electronApp = await electron.launch({
      args: [APP_ROOT],
      env: { ...process.env, DEPTH_ENGINE_PATH: REAL_ENGINE_PATH, DEPTH_TEST: '1' }
    })

    const page: Page = await electronApp.firstWindow()
    await page.waitForLoadState('domcontentloaded')
    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible({ timeout: 15000 })

    // 존재하지 않는 경로 — validateRegularFile이 즉시 거부해 probe가 실패한다(F3/F6과 같은 원칙:
    // 실패한 선택 시도가 main의 currentInput을 바꿔서는 안 된다). selectInputForTest는 실제 버튼 핸들러와
    // 동일하게 실패를 내부에서 잡아 probe-failed로 디스패치하므로 여기서 별도 catch가 필요 없다.
    // 참고: idle에서 시작한 probe 실패는 (기존 fsm.ts 설계상) engineState 자체를 error로 바꾸지 않는다 —
    // PROBE_FAILED가 error로 전이하는 것은 probing 상태에서뿐이고, select-input-started는 selecting 플래그만
    // 세우지 FSM을 probing으로 옮기지 않는다(실제 버튼 핸들러도 동일). 대신 state.error는 engineState와
    // 무관하게 항상 채워지므로(StatusBar가 state.error만으로 배너를 띄움) 에러 문구가 실제로 화면에
    // 나타나는지로 확인하고, "잠기지 않았는가"는 곧바로 정상 선택을 재시도해 끝까지 가는지로 증명한다 —
    // 이게 F1/L-014가 실제로 신경 쓰는 불변식(재시도 가능성)에 더 직접적으로 대응한다.
    await page.evaluate(() => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다')
      return hook.selectInputForTest('/tmp/depth-studio-real-flow-nonexistent-input.mp4')
    })

    await expect(page.locator('.status-bar__error')).toBeVisible({ timeout: 5000 })

    // 곧바로 유효한 파일로 재시도 — selecting 플래그가 풀려 있어야 하고(안 풀렸다면 아래 selectInputForTest가
    // 실질적으로 무시되어 이후 단언이 전부 실패한다), 실제로 probe가 다시 왕복해 ready까지 가야 한다.
    workDir = mkdtempSync(path.join(tmpdir(), 'depth-studio-real-flow-recover-e2e-'))
    const outputPath = path.join(workDir, 'cfr24.depth.mp4')

    await page.evaluate((inPath) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다')
      return hook.selectInputForTest(inPath)
    }, FIXTURE_PATH)

    const afterRecovery = await page.evaluate(() => window.__DEPTH_STUDIO_TEST__?.getDebugSnapshot())
    expect(afterRecovery?.engineState, 'probe 실패 후에도 잠기지 않고 재선택이 성공해야 함').toBe('ready')

    await page.evaluate((outPath) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다')
      return hook.startForTest(outPath, { previewFps: 0 })
    }, outputPath)

    await expect(page.getByRole('button', { name: 'Finder에서 보기' })).toBeVisible({ timeout: 60_000 })
    expect(existsSync(outputPath)).toBe(true)

    await electronApp.close()
    electronApp = undefined
  })

  // F4: spawn() 자체가 실패(실행 파일 없음)해도 EngineSupervisor가 'error' 이벤트 하나로 조용히 정리되고
  // 렌더러가 응답 없이 멈추지 않는지 확인한다. DEPTH_ENGINE_PATH를 존재하지 않는 경로로 지정해 재현한다 —
  // 이 시나리오는 실제 엔진 바이너리를 필요로 하지 않지만, 같은 describe 안에 두어 skip 조건을 공유한다.
  test('엔진 실행 파일이 없으면 spawn 오류가 error 이벤트로 표면화되고 앱이 멈추지 않는다', async () => {
    test.setTimeout(20_000)

    electronApp = await electron.launch({
      args: [APP_ROOT],
      env: {
        ...process.env,
        DEPTH_ENGINE_PATH: '/tmp/depth-studio-real-flow-nonexistent-engine-binary',
        DEPTH_TEST: '1'
      }
    })

    const page: Page = await electronApp.firstWindow()
    await page.waitForLoadState('domcontentloaded')
    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible({ timeout: 15000 })

    await page.evaluate((inPath) => {
      const hook = window.__DEPTH_STUDIO_TEST__
      if (!hook) throw new Error('__DEPTH_STUDIO_TEST__ 훅이 없습니다')
      return hook.selectInputForTest(inPath)
    }, FIXTURE_PATH)

    // probe는 절대 성공하지 못하므로(엔진이 뜬 적이 없음) 결국 시간 초과 또는 spawn 오류로 실패한다 —
    // 어느 쪽이든 state.error가 채워지고 화면에 에러 배너가 뜨는지로 "멈추지 않았다"를 확인한다.
    await expect(page.locator('.status-bar__error')).toBeVisible({ timeout: 15000 })

    const snapshot = await page.evaluate(() => window.depthStudio.getStateSnapshot())
    expect(snapshot.error).not.toBeNull()
    expect(snapshot.error?.code, `실측 코드: ${snapshot.error?.code}`).toBe('engine_spawn_failed')

    // 앱 자체가 여전히 응답하는지(크래시/멈춤 없이) — 창이 계속 살아있고 IPC가 응답한다는 것 자체가 증거.
    await expect(page.getByText('Depth Anything Video Studio')).toBeVisible()

    await electronApp.close()
    electronApp = undefined
  })
})
