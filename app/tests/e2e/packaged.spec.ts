// Playwright 패키징된 .app E2E — electron-builder로 실제 만든 .app 번들이 (개발 트리가 아니라) 그 자체로
// 오프라인 로컬 변환을 완결하는지 증명한다. Phase 4 (electron_architecture.md §7 / plan_review_synthesis.md A10).
// PACKAGED_APP_PATH 환경변수(.app 번들 경로)가 없으면 명확한 메시지와 함께 건너뛴다 — 평소 `npx playwright test`
// 실행에서는 scripts/package-app.sh를 매번 돌리지 않으므로 기본적으로 skip 상태가 정상이다.
// bench-results/offline_nettop.txt에 오프라인 증거도 함께 남긴다 — README.md의 "오프라인 보증 방식" 참고.
//
// 오프라인 증거 방법론(중요 — 실측으로 확정한 내용):
// - `nettop -P -L N`은 sudo 없이는 실제 트래픽이 있는 참조 프로세스(curl로 실제 HTTPS 요청 중인 프로세스)에
//   대해서도 CSV 헤더만 내보내고 데이터 행을 전혀 내보내지 않는다(이 저장소에서 직접 검증함) — 즉 이 캡처가
//   "0행"이어도 그 자체만으로는 무권한 방식의 한계 때문일 뿐 "연결이 없었다"의 확증이 아니다.
// - 반면 `lsof -i`(권한 상승 없이)는 다른 프로세스의 실제 소켓을 문제없이 열거한다(이 저장소에서 직접 검증함).
//   그래서 여기서는 nettop 캡처를 계속 남기되(코디네이터 지시 원문 반영, 실패하지 않으면 남는 그대로 기록),
//   실질적인 "있다/없다" 판정은 job 진행 중 반복 폴링한 `lsof -i` 결과를 우리 프로세스 이름으로 필터링해 사용한다.
// - 그래도 이것은 폴링 스냅숏이며 진짜 네트워크 차단(sudo 필요)이 아니다 — "관찰 증거"이지 강제 검증이 아니다.
import { execFile, spawn } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { promisify } from 'node:util'
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'

const execFileAsync = promisify(execFile)

const APP_DIR = path.resolve(__dirname, '..', '..')
const REPO_ROOT = path.resolve(APP_DIR, '..')
const NATIVE_RELEASE_DIR = path.join(REPO_ROOT, 'native/DepthEngine/.build/release')
const OUTPUT_VERIFY_PATH = path.join(NATIVE_RELEASE_DIR, 'output-verify')
const FIXTURE_PATH = path.join(REPO_ROOT, 'fixtures/cfr24.mp4')
const EVIDENCE_OUTPUT_PATH = path.join(REPO_ROOT, 'bench-results', 'offline_nettop.txt')

// lsof COMMAND 컬럼은 프로세스 이름을 잘라 보여준다("Depth Anything Video Studio" -> "Depth Any" 등) —
// 그래서 정확한 이름 대신 흔치 않은 접두어로 부분일치시킨다. 엔진과 Electron 메인/헬퍼 프로세스를 모두 잡는다.
const TARGET_NAME_FRAGMENTS = ['depth-engine', 'Depth Any']

const PACKAGED_APP_PATH = process.env.PACKAGED_APP_PATH

function findAppExecutable(appBundlePath: string): string {
  const macOSDir = path.join(appBundlePath, 'Contents', 'MacOS')
  const entries = readdirSync(macOSDir)
  if (entries.length !== 1) {
    throw new Error(`Contents/MacOS 안에 실행 파일이 정확히 1개가 아닙니다(${macOSDir}): ${entries.join(', ')}`)
  }
  return path.join(macOSDir, entries[0])
}

/** job 진행 중 `lsof -i`를 주기적으로 돌려 대상 프로세스 이름이 포함된 줄만 모은다(멈추려면 stop()). */
function startLsofPolling(intervalMs = 500): { stop: () => Promise<string[]> } {
  let active = true
  const matches: string[] = []

  const loop = (async () => {
    while (active) {
      try {
        const { stdout } = await execFileAsync('lsof', ['-i'])
        for (const line of stdout.split('\n')) {
          if (TARGET_NAME_FRAGMENTS.some((fragment) => line.includes(fragment))) {
            matches.push(`[${new Date().toISOString()}] ${line}`)
          }
        }
      } catch {
        // lsof -i는 열린 인터넷 소켓이 하나도 안 잡히면 exit 1을 낸다 — 정상 상황이므로 무시하고 계속 폴링한다.
      }
      await new Promise((resolve) => setTimeout(resolve, intervalMs))
    }
  })()

  return {
    stop: async () => {
      active = false
      await loop
      return matches
    }
  }
}

test.describe('depth-studio 패키징 .app E2E', () => {
  test.skip(
    !PACKAGED_APP_PATH,
    'PACKAGED_APP_PATH 환경변수(.app 번들 경로)가 설정되지 않아 건너뜁니다 — ' +
      'scripts/package-app.sh 실행 후 PACKAGED_APP_PATH="<.app 경로>" npx playwright test tests/e2e/packaged.spec.ts 로 실행하세요.'
  )

  let electronApp: ElectronApplication | undefined
  let workDir: string | undefined
  let nettopProcess: ReturnType<typeof spawn> | undefined

  test.afterEach(async () => {
    if (nettopProcess && !nettopProcess.killed) {
      nettopProcess.kill('SIGTERM')
      nettopProcess = undefined
    }
    if (electronApp) {
      await electronApp.close().catch(() => {})
      electronApp = undefined
    }
    if (workDir) {
      rmSync(workDir, { recursive: true, force: true })
      workDir = undefined
    }
  })

  test('패키징된 .app이 번들 엔진+모델만으로 cfr24.mp4를 오프라인 변환하고 output-verify를 통과한다', async () => {
    test.setTimeout(90_000)

    if (!existsSync(OUTPUT_VERIFY_PATH)) {
      throw new Error(`output-verify 바이너리가 없습니다: ${OUTPUT_VERIFY_PATH} (scripts/build-native.sh 먼저 실행)`)
    }
    if (!existsSync(FIXTURE_PATH)) {
      throw new Error(`픽스처가 없습니다: ${FIXTURE_PATH}`)
    }
    const appBundlePath = PACKAGED_APP_PATH as string
    if (!existsSync(appBundlePath)) {
      throw new Error(`PACKAGED_APP_PATH가 가리키는 .app이 없습니다: ${appBundlePath}`)
    }
    const executablePath = findAppExecutable(appBundlePath)

    workDir = mkdtempSync(path.join(tmpdir(), 'depth-studio-packaged-e2e-'))
    const outputPath = path.join(workDir, 'cfr24.depth.mp4')

    // 오프라인 증거 캡처 시작(코디네이터 지시 원문의 nettop 형태 그대로 유지 + lsof 폴링 보강 — 파일 상단 주석 참고).
    nettopProcess = spawn('nettop', ['-P', '-L', '30', '-p', 'Depth Anything Video Studio', '-p', 'depth-engine'], {
      stdio: ['ignore', 'pipe', 'pipe']
    })
    const nettopChunks: Buffer[] = []
    nettopProcess.stdout?.on('data', (chunk: Buffer) => nettopChunks.push(chunk))
    nettopProcess.stderr?.on('data', (chunk: Buffer) => nettopChunks.push(chunk))
    let nettopSpawnFailed = false
    nettopProcess.on('error', () => {
      nettopSpawnFailed = true
    })
    const lsofPolling = startLsofPolling()

    // 패키징된 앱을 그대로 실행한다 — DEPTH_ENGINE_PATH를 넘기지 않아 번들 엔진(Contents/Resources/engine/
    // depth-engine)과 번들 모델(Contents/Resources/models/...)을 그대로 쓴다. DEPTH_TEST=1만 __TEST__ 훅용.
    electronApp = await electron.launch({
      executablePath,
      env: { ...process.env, DEPTH_TEST: '1', DEPTH_ENGINE_PATH: '' }
    })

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

    // 캡처 종료 및 저장 — 이 시점에서 job은 이미 끝났으므로(위에서 complete까지 대기) 처리 구간을 온전히 포함한다.
    if (nettopProcess && !nettopProcess.killed) {
      nettopProcess.kill('SIGTERM')
      await new Promise((resolve) => {
        const timer = setTimeout(resolve, 2000)
        nettopProcess?.once('exit', () => {
          clearTimeout(timer)
          resolve(undefined)
        })
      })
    }
    const nettopOutput = Buffer.concat(nettopChunks).toString('utf8').trim()
    const lsofMatches = await lsofPolling.stop()

    const header =
      '# depth-studio 오프라인 증거 캡처 (Phase 4)\n' +
      `# 캡처 시각: ${new Date().toISOString()}\n` +
      `# 대상 job: fixtures/cfr24.mp4 -> ${outputPath} (완료까지)\n` +
      '#\n' +
      '# 방법론 및 한계 (직접 실측):\n' +
      '# - nettop -P -L 30 -p "Depth Anything Video Studio" -p "depth-engine": sudo 없이 실행. 실측 결과,\n' +
      '#   무권한 nettop은 실제로 네트워크 활동 중인 참조 프로세스(curl HTTPS 요청)에도 데이터 행을 전혀\n' +
      '#   내보내지 않았다 — 그래서 아래 캡처가 비어 있어도 "연결 없음"의 확증이 아니라 "무권한 nettop의\n' +
      '#   알려진 한계"일 수 있다. 그대로 남긴다(코디네이터 지시 원문 반영).\n' +
      '# - lsof -i 폴링(0.5초 간격, 무권한): 다른 프로세스의 실제 열린 소켓을 문제없이 열거함을 직접 확인했다\n' +
      '#   (참조: curl 연결이 지속되는 동안 다른 프로세스에서 관측 가능) — 그래서 실질적 증거는 이쪽이다.\n' +
      '#   "depth-engine"/"Depth Any"(잘린 이름) 포함 줄만 걸러 아래에 남긴다. 빈 목록 = 폴링 순간들에\n' +
      '#   해당 프로세스의 인터넷 소켓이 하나도 열려 있지 않았음(스냅숏 방식 — 두 폴링 사이 순간은 못 봄).\n' +
      '# - 네트워크 자체를 차단하지는 않았다(sudo 필요, 지시에 따라 시도하지 않음) — 강제 검증이 아니라\n' +
      '#   관찰 증거다.\n' +
      (nettopSpawnFailed ? '# 경고: nettop 프로세스 실행 자체가 실패했습니다.\n' : '') +
      '\n' +
      '## nettop 캡처 (참고용, 위 한계 설명 참고)\n' +
      (nettopOutput || '(캡처된 출력 없음)') +
      '\n\n' +
      `## lsof -i 폴링 결과 — "depth-engine"/"Depth Any" 포함 줄만 (총 ${lsofMatches.length}건)\n` +
      (lsofMatches.length > 0 ? lsofMatches.join('\n') : '(해당 없음 — 폴링 스냅숏 동안 원격 소켓 없음)') +
      '\n'

    mkdirSync(path.dirname(EVIDENCE_OUTPUT_PATH), { recursive: true })
    writeFileSync(EVIDENCE_OUTPUT_PATH, header)

    // 실질적 판정: lsof 폴링에서 잡힌 줄 중 사설/루프백이 아닌 원격 목적지로 보이는 게 있으면 실패시킨다.
    const suspiciousLsofLine = lsofMatches.find(
      (line) => !/(127\.0\.0\.1|::1|localhost|\*:|LISTEN)/i.test(line)
    )
    expect(suspiciousLsofLine, `의심되는 원격 연결 발견(lsof): ${suspiciousLsofLine}`).toBeUndefined()
  })
})
