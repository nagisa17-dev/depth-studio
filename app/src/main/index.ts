// Electron main 프로세스 진입점 — BrowserWindow 수명주기, 보안 설정, IPC 오케스트레이션 전체
// (electron_architecture.md 전체 / depth_plan.md §3,§6 / plan_review_synthesis.md A6~A8)
import { randomUUID } from 'node:crypto'
import { existsSync, statSync } from 'node:fs'
import path from 'node:path'
import { app, BrowserWindow, ipcMain, session } from 'electron'
import { showConfirmOverwriteDialog, showSelectInputDialog, showSelectOutputDialog, revealInFolder } from './dialogs'
import { EngineSupervisor } from './engine-supervisor'
import { mintDepthMediaToken, registerDepthMediaSchemePrivileges, setupDepthMediaProtocol } from './media-protocol'
import { isSameFile } from './path-identity'
import { mergeSettings } from './settings-validation'
import { clearAllTokens, revokeToken } from './token-registry'
import { IPC_CHANNELS, type InputSelectionResult, type RendererMessage, type StateSnapshot } from '../shared/messages'
import type { EngineEvent, JobSettings, MetadataEvent } from '../shared/protocol'

// index.html의 CSP meta 태그와 동일한 정책을 응답 헤더로도 강제한다(방어 심화, electron_architecture.md §1).
const CONTENT_SECURITY_POLICY =
  "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob:; media-src 'self' depthmedia:; connect-src 'self'"

const PROBE_TIMEOUT_MS = 15_000
// F11: __DEPTH_TEST_BUILD__(빌드 시점 상수, electron.vite.config.ts define)가 false인 기본(prod) 빌드에서는
// 아래 if(IS_TEST_MODE) 블록 전체가 정적으로 죽은 코드가 되어 번들에서 제거된다 — DEPTH_TEST=1을 런타임에
// 아무리 설정해도 테스트 훅 IPC 채널 자체가 존재하지 않는다. 테스트 빌드 안에서는 여전히 런타임 env var로
// 켜고 끈다(같은 테스트 빌드를 smoke/real-engine/real-flow가 서로 다른 시나리오로 재사용하므로).
const IS_TEST_MODE =
  typeof __DEPTH_TEST_BUILD__ !== 'undefined' && __DEPTH_TEST_BUILD__ && process.env.DEPTH_TEST === '1'

// depthmedia:// 스킴 권한은 app.whenReady() 이전(모듈 로드 시점)에 등록해야 한다 — Electron 요구사항.
registerDepthMediaSchemePrivileges()

let mainWindow: BrowserWindow | null = null
const engine = new EngineSupervisor()

interface InputSelection {
  token: string
  absolutePath: string
  fileName: string
}

let currentInput: InputSelection | null = null
let currentOutputPath: string | null = null
// F13: 완료 출력 토큰은 'complete' 이벤트 도착 시 "한 번만" 발급하고 여기 캐시해 둔다. 예전에는
// buildSnapshotPayload가 호출될 때마다(reload/스냅숏 폴링마다) 새 토큰을 발급하면서 이전 토큰을 폐기하지
// 않아 세션 내내 Map이 무한히 자랐다(F13 버그). A8의 "요청마다 새 토큰" 의도는 "완료가 바뀔 때마다 회전"으로
// 지키고, 같은 완료에 대한 반복 폴링은 이미 발급된 토큰을 재사용한다.
let completedOutputToken: string | null = null

const snapshotState: Omit<StateSnapshot, 'completedOutputToken'> = {
  input: null,
  metadata: null,
  outputPath: null,
  activeJobId: null,
  lastProgress: null,
  complete: null,
  cancelled: null,
  error: null,
  engineReady: false,
  crashed: null
}

function buildSnapshotPayload(): StateSnapshot {
  return {
    ...snapshotState,
    completedOutputToken
  }
}

function sendToRenderer(message: RendererMessage): void {
  // before-quit -> engine.shutdown() 대기(최대 3s) 동안 창이 이미 destroy됐을 수 있다 — 그 사이 도착하는
  // 엔진 이벤트가 destroyed webContents에 send()를 던져 main 프로세스에서 미처리 예외가 되지 않게 방어한다.
  if (!mainWindow || mainWindow.isDestroyed() || mainWindow.webContents.isDestroyed()) return
  mainWindow.webContents.send(IPC_CHANNELS.events, message)
}

function pushSnapshot(): void {
  sendToRenderer({ kind: 'snapshot', snapshot: buildSnapshotPayload() })
}

function validateRegularFile(filePath: string): void {
  if (!path.isAbsolute(filePath)) {
    throw new Error('절대 경로가 아닙니다')
  }
  let stat: ReturnType<typeof statSync>
  try {
    stat = statSync(filePath)
  } catch {
    throw new Error('파일을 찾을 수 없습니다')
  }
  if (!stat.isFile()) {
    throw new Error('일반 파일이 아닙니다')
  }
}


/** probe 커맨드를 보내고 이 특정 요청의 metadata/error 이벤트를 기다린다.
 *  F9: requestId로 짝지어 응답을 매칭한다 — 겹치는 probe 요청(빠른 연속 재선택) 중 먼저 보낸 요청의
 *  늦은 응답이 나중 요청의 결과를 가로채는 경합을 막는다(예전에는 "다음에 오는 metadata/error"로만 근사). */
function probeAndAwaitMetadata(inputPath: string, requestId: string): Promise<MetadataEvent> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      cleanup()
      reject(new Error('메타데이터 조회 시간이 초과되었습니다'))
    }, PROBE_TIMEOUT_MS)

    const onEvent = (event: EngineEvent): void => {
      if (event.type === 'metadata' && event.requestId === requestId) {
        cleanup()
        resolve(event)
      } else if (event.type === 'error' && event.requestId === requestId) {
        cleanup()
        reject(new Error(event.message))
      }
    }
    const onCrash = (): void => {
      cleanup()
      reject(new Error('엔진이 예기치 않게 종료되어 메타데이터를 가져오지 못했습니다'))
    }
    function cleanup(): void {
      clearTimeout(timer)
      engine.off('event', onEvent)
      engine.off('crash', onCrash)
    }

    engine.on('event', onEvent)
    engine.on('crash', onCrash)
    engine.probe(inputPath, requestId)
  })
}

async function selectAndProbe(filePath: string): Promise<InputSelectionResult> {
  validateRegularFile(filePath)
  // F3: 문자열 비교(path.resolve)만으로는 심볼릭 링크/하드링크/APFS 대소문자 비구분 중복 경로를 놓친다 —
  // device+inode 비교로 "실제로 같은 파일"인지 확인한다.
  if (currentOutputPath && isSameFile(filePath, currentOutputPath)) {
    throw new Error('입력과 출력 경로가 동일할 수 없습니다')
  }

  // F6과 같은 원칙: probe가 실제로 성공한 "뒤"에만 currentInput/snapshotState를 바꾼다. probe가 실패하면
  // 렌더러는 input-selected를 디스패치하지 않아 화면엔 이전 선택이 그대로 남는데, 여기서 먼저 상태를
  // 바꿔버리면 main은 "새 파일이 선택됨", 렌더러는 "이전 파일이 선택됨"으로 어긋난다.
  const requestId = randomUUID()
  const meta = await probeAndAwaitMetadata(filePath, requestId)

  const previousToken = currentInput?.token ?? null
  const token = mintDepthMediaToken(filePath)
  currentInput = { token, absolutePath: filePath, fileName: path.basename(filePath) }
  snapshotState.input = { token, fileName: currentInput.fileName }
  snapshotState.metadata = meta
  // F2: 새 입력을 성공적으로 골랐다는 것은 사용자가 이전 crash를 이미 지나쳤다는 뜻 — 더 이상 유효하지 않다.
  snapshotState.crashed = null
  // F13: 이전 입력 토큰은 이제 아무도 참조하지 않는다 — 폐기하지 않으면 재선택마다 Map이 계속 자란다.
  revokeToken(previousToken)

  return { token, fileName: currentInput.fileName, meta }
}

async function startJob(inputPath: string, outputPath: string, settings: JobSettings): Promise<{ jobId: string }> {
  validateRegularFile(inputPath)
  if (isSameFile(inputPath, outputPath)) {
    throw new Error('입력과 출력 경로가 동일할 수 없습니다')
  }

  const jobId = randomUUID()
  // F6: engine.start()는 이미 진행 중인 job이 있으면 던진다 — snapshot을 먼저 바꿔두면 실패한 시작
  // 시도인데도 main이 "새 job이 진행 중"이라고 잘못 믿게 된다. 실제로 커맨드를 보낸 "뒤"에만 반영한다.
  engine.start(jobId, inputPath, outputPath, settings)

  snapshotState.activeJobId = jobId
  snapshotState.lastProgress = null
  snapshotState.complete = null
  snapshotState.cancelled = null
  snapshotState.error = null
  // F13: 새 job을 시작했다는 것은 이전 완료 출력을 더 이상 이 세션의 "현재 완료 결과"로 보지 않는다는
  // 뜻이다 — 이전 완료 토큰을 폐기한다(회전).
  revokeToken(completedOutputToken)
  completedOutputToken = null

  return { jobId }
}

function applyEventToSnapshot(event: EngineEvent): void {
  switch (event.type) {
    case 'ready':
      snapshotState.engineReady = true
      break
    case 'metadata':
      snapshotState.metadata = event
      break
    case 'progress':
      snapshotState.lastProgress = event
      break
    case 'complete':
      snapshotState.complete = event
      snapshotState.activeJobId = null
      // F13: 이 완료에 대한 토큰을 정확히 한 번만 발급하고 캐시한다 — 이후 폴링(getStateSnapshot/reload)은
      // 이 캐시를 재사용한다(같은 완료를 반복 조회할 때마다 새로 발급하던 것이 누수의 원인이었다).
      revokeToken(completedOutputToken)
      completedOutputToken = mintDepthMediaToken(event.outputPath)
      break
    case 'cancelled':
      snapshotState.cancelled = event
      snapshotState.activeJobId = null
      break
    case 'error':
      snapshotState.error = event
      snapshotState.activeJobId = null
      break
    default:
      break
  }
}

engine.on('event', (event, previewPayload) => {
  applyEventToSnapshot(event)

  const message: RendererMessage = {
    kind: 'engine-event',
    event,
    previewImage: previewPayload ? new Uint8Array(previewPayload) : undefined,
    // F13: applyEventToSnapshot이 이미 이 completion에 대해 딱 한 번 발급해 캐시해 둔 토큰을 그대로 쓴다
    // (여기서 또 mintDepthMediaToken을 부르면 같은 완료에 토큰이 2개 발급되는 셈이라 낭비다).
    outputToken: event.type === 'complete' ? (completedOutputToken ?? undefined) : undefined
  }
  sendToRenderer(message)
})

engine.on('crash', ({ code, signal }) => {
  snapshotState.activeJobId = null
  // F2: 라이브 push(sendToRenderer)만으로는 그 순간 창이 없거나 reload 중이면 유실된다 — 다음
  // getStateSnapshot/did-finish-load pull에서도 crash를 알 수 있도록 snapshot에도 남겨 둔다.
  snapshotState.crashed = { code, signal: signal ?? null }
  sendToRenderer({ kind: 'engine-crashed', code, signal: signal ?? null })
})

// stderr=링버퍼(UI 로그 패널) — electron_architecture.md §4. 엔진의 사람이 읽는 로그를 그대로 로그 패널에 흘려보낸다.
engine.on('stderr-log', (line) => {
  sendToRenderer({
    kind: 'engine-event',
    event: { version: 1, type: 'log', level: 'info', message: line }
  })
})

function isTrustedNavigation(window: BrowserWindow, navigationUrl: string): boolean {
  try {
    const current = new URL(window.webContents.getURL())
    const target = new URL(navigationUrl)
    return current.origin === target.origin && current.pathname === target.pathname
  } catch {
    return false
  }
}

function createWindow(): BrowserWindow {
  const window = new BrowserWindow({
    width: 1360,
    height: 860,
    minWidth: 1100,
    minHeight: 700,
    show: false,
    backgroundColor: '#0b0d10',
    title: 'Depth Anything Video Studio',
    webPreferences: {
      preload: path.join(__dirname, '../preload/index.js'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false
    }
  })

  window.once('ready-to-show', () => window.show())
  window.on('closed', () => {
    if (mainWindow === window) mainWindow = null
  })

  // 외부 navigation/새 창/원격 로딩 차단 (electron_architecture.md §1)
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  window.webContents.on('will-navigate', (event, navigationUrl) => {
    if (!isTrustedNavigation(window, navigationUrl)) {
      event.preventDefault()
    }
  })

  // renderer reload(did-finish-load 재발생) → 스냅숏 재전달
  window.webContents.on('did-finish-load', () => {
    pushSnapshot()
  })

  if (!app.isPackaged && process.env['ELECTRON_RENDERER_URL']) {
    void window.loadURL(process.env['ELECTRON_RENDERER_URL'])
  } else {
    void window.loadFile(path.join(__dirname, '../renderer/index.html'))
  }

  return window
}

function installCspResponseHeader(): void {
  session.defaultSession.webRequest.onHeadersReceived((details, callback) => {
    callback({
      responseHeaders: {
        ...details.responseHeaders,
        'Content-Security-Policy': [CONTENT_SECURITY_POLICY]
      }
    })
  })
}

function registerIpcHandlers(): void {
  ipcMain.handle(IPC_CHANNELS.selectInput, async () => {
    if (!mainWindow) return null
    const filePath = await showSelectInputDialog(mainWindow)
    if (!filePath) return null
    return selectAndProbe(filePath)
  })

  ipcMain.handle(IPC_CHANNELS.getDroppedPath, async (_event, droppedPath: unknown) => {
    if (typeof droppedPath !== 'string' || droppedPath.length === 0) {
      throw new Error('유효하지 않은 드롭 경로입니다')
    }
    return selectAndProbe(droppedPath)
  })

  ipcMain.handle(IPC_CHANNELS.selectOutput, async (_event, defaultName: unknown) => {
    if (!mainWindow) return null
    const name = typeof defaultName === 'string' && defaultName.length > 0 ? defaultName : 'depth-output.mp4'
    const filePath = await showSelectOutputDialog(mainWindow, name)
    if (!filePath) return null
    currentOutputPath = filePath
    snapshotState.outputPath = filePath
    return filePath
  })

  ipcMain.handle(IPC_CHANNELS.probe, async (_event, token: unknown) => {
    if (typeof token !== 'string' || !currentInput || currentInput.token !== token) {
      throw new Error('알 수 없는 입력 토큰입니다')
    }
    return probeAndAwaitMetadata(currentInput.absolutePath, randomUUID())
  })

  ipcMain.handle(IPC_CHANNELS.start, async (_event, settingsInput: unknown) => {
    if (!currentInput) throw new Error('입력 파일이 선택되지 않았습니다')
    if (!currentOutputPath) throw new Error('출력 경로가 선택되지 않았습니다')

    // 저장 대화상자 자체가 새로 고른 이름의 덮어쓰기는 이미 확인한다 — 여기서는 "같은 출력 경로로 재실행"처럼
    // 대화상자를 거치지 않고 기존 완료 파일을 덮어쓰게 되는 경우를 추가로 확인한다.
    if (existsSync(currentOutputPath) && mainWindow) {
      const confirmed = await showConfirmOverwriteDialog(mainWindow, currentOutputPath)
      if (!confirmed) {
        throw new Error('사용자가 덮어쓰기를 취소했습니다')
      }
    }

    const settings = mergeSettings(settingsInput)
    return startJob(currentInput.absolutePath, currentOutputPath, settings)
  })

  ipcMain.handle(IPC_CHANNELS.cancel, async () => {
    if (!snapshotState.activeJobId) return
    engine.cancel(snapshotState.activeJobId)
  })

  ipcMain.handle(IPC_CHANNELS.confirmOverwrite, async (_event, pathLabel: unknown) => {
    if (!mainWindow) return false
    return showConfirmOverwriteDialog(mainWindow, typeof pathLabel === 'string' ? pathLabel : '')
  })

  ipcMain.handle(IPC_CHANNELS.revealOutput, async () => {
    if (snapshotState.complete?.outputPath) {
      revealInFolder(snapshotState.complete.outputPath)
    }
  })

  ipcMain.handle(IPC_CHANNELS.getStateSnapshot, async () => buildSnapshotPayload())

  if (IS_TEST_MODE) {
    // 기존 훅 — start 파이프라인을 곧장 구동한다(엔진이 이 최초 spawn에서 spawn+ready를 맞는다).
    // real-engine.spec.ts/packaged.spec.ts가 계속 이 훅을 쓴다 — 정상적인 "start까지 끝나는" 시나리오
    // 자체는 여전히 유효한 신호이므로 유지한다. 다만 이 훅만으로는 L-014가 지적하는 실사용 수명주기
    // (probe 시점 spawn) 버그를 못 잡는다 — 아래 test-select-*가 그 실제 경로를 탄다.
    ipcMain.handle(IPC_CHANNELS.testTriggerStart, async (_event, args: unknown) => {
      const { inputPath, outputPath, settings } = args as {
        inputPath: string
        outputPath: string
        settings?: Partial<JobSettings>
      }
      validateRegularFile(inputPath)
      const token = mintDepthMediaToken(inputPath)
      currentInput = { token, absolutePath: inputPath, fileName: path.basename(inputPath) }
      currentOutputPath = outputPath
      snapshotState.input = { token, fileName: currentInput.fileName }
      snapshotState.outputPath = outputPath

      const { jobId } = await startJob(inputPath, outputPath, mergeSettings(settings))
      return { token, jobId }
    })

    // F1/L-014: real-flow.spec.ts용 — 네이티브 파일 대화상자만 건너뛰고, 그 뒤로는 실제 버튼 클릭과 완전히
    // 같은 코드 경로(selectAndProbe -> probe 시점 spawn+ready, 이후 진짜 IPC_CHANNELS.start)를 그대로 탄다.
    // testTriggerStart처럼 currentInput/snapshotState를 직접 조작해 지름길로 가지 않는다 — 그 지름길이
    // 바로 spawn 타이밍이 실사용과 달라 F1 버그를 가려버린 원인이었다.
    ipcMain.handle(IPC_CHANNELS.testSelectInput, async (_event, inputPath: unknown) => {
      if (typeof inputPath !== 'string' || inputPath.length === 0) {
        throw new Error('유효하지 않은 입력 경로입니다')
      }
      return selectAndProbe(inputPath)
    })

    ipcMain.handle(IPC_CHANNELS.testSelectOutput, async (_event, outputPath: unknown) => {
      if (typeof outputPath !== 'string' || !path.isAbsolute(outputPath)) {
        throw new Error('출력 경로는 절대 경로 문자열이어야 합니다')
      }
      // 실제 selectOutput 핸들러와 동일 — 대화상자만 생략한다.
      currentOutputPath = outputPath
      snapshotState.outputPath = outputPath
      return outputPath
    })
  }
}

app.whenReady().then(() => {
  setupDepthMediaProtocol()
  installCspResponseHeader()
  registerIpcHandlers()
  mainWindow = createWindow()

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) {
      mainWindow = createWindow()
    }
  })
})

// macOS 전용 배포(depth_plan.md §1) — dock 관례를 흉내내지 않고 창이 모두 닫히면 그냥 종료한다.
app.on('window-all-closed', () => {
  app.quit()
})

let shuttingDown = false
app.on('before-quit', (event) => {
  if (shuttingDown) return
  // F13: 세션이 끝나는 시점 — 남아있는 depthmedia:// 토큰을 전부 폐기한다(위생 목적. 프로세스 자체가
  // 곧 종료되어 메모리는 어차피 회수되지만, before-quit 훅 배선을 명시적으로 남겨 둔다).
  clearAllTokens()
  if (!engine.isRunning()) return
  event.preventDefault()
  shuttingDown = true
  void engine.shutdown().finally(() => {
    app.quit()
  })
})
