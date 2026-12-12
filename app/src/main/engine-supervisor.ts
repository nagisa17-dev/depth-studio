// EngineSupervisor — Swift depth-engine 프로세스 spawn/감시/상태·취소 에스컬레이션 (electron_architecture.md §4)
// Phase 2 완료 — 실엔진(`DepthEngineCLI ipc --ipc-fd N`, native/DepthEngine/Sources/DepthEngineCLI/IPCServer.swift)
// 대상 통합 검증은 tests/e2e/real-engine.spec.ts. mock-engine.cjs 기반 스모크(tests/e2e/smoke.spec.ts)는 그대로 유지.
import { spawn, type ChildProcess } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { existsSync, readdirSync, unlinkSync } from 'node:fs'
import path from 'node:path'
import type { Readable, Writable } from 'node:stream'
import { app } from 'electron'
import { encodeJsonFrame, IPCFrameDecoder, type IPCFrame } from './ipc-codec'
import { EventValidationError, parseEngineEvent } from './event-validator'
import type {
  CancelCommand,
  EngineCommand,
  EngineEvent,
  JobSettings,
  ProbeCommand,
  ShutdownCommand,
  StartCommand
} from '../shared/protocol'

const CANCEL_SIGTERM_DELAY_MS = 3000
const CANCEL_SIGKILL_DELAY_MS = 2000
const SHUTDOWN_SIGTERM_DELAY_MS = 1000
const SHUTDOWN_SIGKILL_DELAY_MS = 2000
const STDERR_RING_BUFFER_LINES = 500

/** 개발 기본 경로 — packaged 앱은 extraResources(process.resourcesPath) 아래로 옮겨진다.
 *  electron-builder.yml extraResources가 `DepthEngineCLI`를 `engine/depth-engine`으로 이름을 바꿔 복사한다. */
function defaultEnginePath(): string {
  if (app.isPackaged) {
    return path.join(process.resourcesPath, 'engine', 'depth-engine')
  }
  // dev: electron-vite 빌드 산출물 out/main/index.js 기준 3단계 위가 depth-studio 저장소 루트.
  return path.resolve(
    __dirname,
    '../../..',
    'native/DepthEngine/.build/release/DepthEngineCLI'
  )
}

/** DEPTH_ENGINE_PATH 환경변수가 있으면 그것을 우선한다 (테스트는 tests/mock-engine.cjs를 가리킨다) */
export function resolveEnginePath(): string {
  return process.env.DEPTH_ENGINE_PATH || defaultEnginePath()
}

/** packaged 번들 안 모델 경로 — electron-builder.yml extraResources: models/DepthAnythingV2SmallF16.mlmodelc.
 *  엔진의 --model 자동탐색(defaultModelURL, 실행파일 기준 상위로 "resources/models/..."를 찾아 올라감)은
 *  dev 저장소 레이아웃(<repo>/resources/models/...)을 전제로 한다 — packaged 번들은 구조가 달라
 *  (Contents/Resources/engine/depth-engine 기준으로 형제 폴더가 models/) 자동탐색이 맞지 않을 수 있으므로
 *  packaged일 때만 --model을 명시로 넘겨 자동탐색에 의존하지 않는다(dev/mock 경로는 이미 자동탐색으로 검증됨).
 */
function packagedModelPath(): string {
  return path.join(process.resourcesPath, 'models', 'DepthAnythingV2SmallF16.mlmodelc')
}

/** 완료 출력 경로로부터 엔진이 실제로 남겼을 수 있는 partial 파일들을 찾는다.
 *  F2: VideoEncoder.swift는 `<out>.partial-<uuid8>.mp4`(8-hex 접미사, 충돌 회피용)로 쓰므로 고정 접미사로는
 *  찾을 수 없다 — 같은 디렉터리에서 "<outputPath 파일명>.partial-********.mp4" 패턴을 glob으로 찾는다.
 *  outputPath의 파일명으로 접두 매칭하므로 다른 job(다른 출력 경로) 소유 partial은 절대 건드리지 않는다. */
function findPartialFiles(outputPath: string): string[] {
  const dir = path.dirname(outputPath)
  const base = path.basename(outputPath)
  const pattern = new RegExp(`^${base.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\.partial-[0-9a-f]{8}\\.mp4$`)
  let entries: string[]
  try {
    entries = readdirSync(dir)
  } catch {
    return []
  }
  return entries.filter((name) => pattern.test(name)).map((name) => path.join(dir, name))
}

/** null = 아직 종료되지 않음/원인 미상(예기치 않은 crash로 취급). 그 외는 우리가 스스로 유발한 종료.
 *  F4: 'spawn-error' = spawn() 자체가 실패(실행 파일 없음/권한 없음 등) — child가 실제로 뜬 적이 없다. */
type ExitReason = 'shutdown' | 'cancel-forced' | 'protocol-error' | 'spawn-error' | null

type SupervisorEventMap = {
  /** 엔진이 보낸 이벤트 프레임 하나. previewPayload는 preview 이벤트일 때만 non-null. */
  event: [event: EngineEvent, previewPayload: Buffer | null]
  'stderr-log': [line: string]
  'process-exit': [info: { code: number | null; signal: NodeJS.Signals | null; expected: boolean }]
  /** 예기치 않은 프로세스 종료(사용자가 요청하지 않은 shutdown/kill이 아닌 경우) */
  crash: [info: { code: number | null; signal: NodeJS.Signals | null }]
}

/** Swift depth-engine 서브프로세스 하나를 감시하는 세션 — 앱 실행 중 지연 spawn되어 계속 재사용된다 */
export class EngineSupervisor extends EventEmitter {
  private readonly enginePath: string
  private child: ChildProcess | null = null
  private decoder = new IPCFrameDecoder()
  private stderrBuffer: string[] = []
  private currentJobId: string | null = null
  private currentOutputPath: string | null = null
  /** 이번 종료가 "우리가 의도한" 것인지와 그 이유 — handleExit이 crash 오탐/오보고를 피하는 데 쓴다. */
  private exitReason: ExitReason = null
  private cancelTimers: NodeJS.Timeout[] = []

  constructor(enginePath: string = resolveEnginePath()) {
    super()
    this.enginePath = enginePath
  }

  override on<K extends keyof SupervisorEventMap>(
    event: K,
    listener: (...args: SupervisorEventMap[K]) => void
  ): this {
    return super.on(event, listener as (...args: unknown[]) => void)
  }

  override emit<K extends keyof SupervisorEventMap>(event: K, ...args: SupervisorEventMap[K]): boolean {
    return super.emit(event, ...args)
  }

  isRunning(): boolean {
    return this.child !== null
  }

  getStderrTail(maxLines = 200): string[] {
    return this.stderrBuffer.slice(-maxLines)
  }

  /** GUI -> 엔진: 입력 파일 메타데이터 조회 요청 (엔진을 필요 시 지연 spawn한다).
   *  F9: requestId로 응답(metadata/error)을 이 특정 호출과 짝짓는다 — 연속 재선택 시 먼저 보낸 probe의
   *  응답이 나중에 도착해 최신 선택을 덮어쓰는 경합을 막는다. */
  probe(inputPath: string, requestId: string): void {
    this.ensureSpawned()
    const cmd: ProbeCommand = { version: 1, type: 'probe', inputPath, requestId }
    this.sendCommand(cmd)
  }

  /** GUI -> 엔진: 처리 작업 시작. 단일 job 강제 — 이미 진행 중인 job이 있으면 거부한다. */
  start(jobId: string, inputPath: string, outputPath: string, settings: JobSettings): void {
    if (this.currentJobId !== null) {
      throw new Error(`이미 진행 중인 job(${this.currentJobId})이 있어 새 job을 시작할 수 없습니다`)
    }
    this.ensureSpawned()
    this.currentJobId = jobId
    this.currentOutputPath = outputPath
    const cmd: StartCommand = { version: 1, type: 'start', jobId, inputPath, outputPath, settings }
    this.sendCommand(cmd)
  }

  /** GUI -> 엔진: 취소 요청 + 에스컬레이션 타이머 시작(3s -> SIGTERM -> +2s -> SIGKILL) */
  cancel(jobId: string): void {
    if (!this.child) return
    const cmd: CancelCommand = { version: 1, type: 'cancel', jobId }
    this.sendCommand(cmd)
    this.scheduleCancelEscalation()
  }

  /** before-quit 등에서 호출 — shutdown 명령 -> 1s -> SIGTERM -> +2s -> SIGKILL, 프로세스 종료까지 대기 */
  async shutdown(): Promise<void> {
    this.clearCancelTimers()
    const child = this.child
    if (!child) return

    this.exitReason = 'shutdown'

    return new Promise<void>((resolve) => {
      let settled = false
      const finish = (): void => {
        if (settled) return
        settled = true
        clearTimeout(sigtermTimer)
        clearTimeout(sigkillTimer)
        resolve()
      }
      child.once('exit', finish)

      try {
        this.sendCommand<ShutdownCommand>({ version: 1, type: 'shutdown' })
      } catch {
        // stdin이 이미 닫혀 있을 수 있다 — 무시하고 타이머로 강제 종료를 진행한다.
      }

      const sigtermTimer = setTimeout(() => {
        child.kill('SIGTERM')
      }, SHUTDOWN_SIGTERM_DELAY_MS)
      const sigkillTimer = setTimeout(() => {
        child.kill('SIGKILL')
      }, SHUTDOWN_SIGTERM_DELAY_MS + SHUTDOWN_SIGKILL_DELAY_MS)
    })
  }

  private ensureSpawned(): void {
    if (this.child) return

    // 실엔진은 `DepthEngineCLI ipc --ipc-fd N [--model <path>]` 서브커맨드 형태다(Phase 2 완료, main.swift runIPC).
    // packaged 빌드에서만 --model을 명시한다 — 위 packagedModelPath() 주석 참고.
    // DEPTH_ENGINE_PATH로 지정하는 mock-engine.cjs는 argv를 아예 읽지 않으므로 이 인자들을 무시해도 무해하다.
    const args = ['ipc', '--ipc-fd', '3']
    if (app.isPackaged) {
      args.push('--model', packagedModelPath())
    }
    const child = spawn(this.enginePath, args, {
      stdio: ['pipe', 'pipe', 'pipe', 'pipe'],
      shell: false
    })

    this.child = child
    this.decoder = new IPCFrameDecoder()
    this.exitReason = null

    // 인덱스 3 = 이벤트 전용 fd (Node가 'pipe' 4개를 요청하면 child.stdio[3]에 소켓을 만든다).
    // @types/node는 표준 stdin/stdout/stderr(0~2)만 개별 타입을 부여하므로 캐스팅이 필요하다.
    const fd3 = child.stdio[3] as Readable
    fd3.on('data', (chunk: Buffer) => this.handleFd3Data(chunk))
    fd3.on('error', (err) => this.handleProtocolError(`fd3 스트림 오류: ${String(err)}`))

    child.stderr?.setEncoding('utf8')
    child.stderr?.on('data', (text: string) => {
      for (const line of text.split('\n')) {
        if (line.length === 0) continue
        this.stderrBuffer.push(line)
        if (this.stderrBuffer.length > STDERR_RING_BUFFER_LINES) this.stderrBuffer.shift()
        this.emit('stderr-log', line)
      }
    })
    // --ipc-fd 모드에서 stdout에는 프로토콜이 실리지 않는다(스펙) — backpressure만 방지한다.
    child.stdout?.resume()

    // F4: spawn() 자체가 실패(실행 파일 없음/권한 없음 등)하면 'error'가 발생한다 — 방치하면 렌더러가
    // 영원히 응답을 못 받고, ensureSpawned()의 `if (this.child) return` 가드 때문에 재시도조차 막힌다.
    child.on('error', (err) => this.handleSpawnError(child, err))
    // 이미 새 child로 대체된 뒤 도착한 지연 'exit' 이벤트가 새 child의 상태를 잘못 리셋하지 않도록
    // 이벤트 발생 시점의 child 참조로 "현재 child가 맞는지" 먼저 확인한다.
    child.on('exit', (code, signal) => {
      if (this.child !== child) return
      this.handleExit(code, signal)
    })
  }

  private handleSpawnError(child: ChildProcess, err: Error): void {
    if (this.child !== child) return
    this.exitReason = 'spawn-error'
    const errorEvent: EngineEvent = {
      version: 1,
      type: 'error',
      jobId: this.currentJobId ?? undefined,
      code: 'engine_spawn_failed',
      message: `엔진 프로세스를 시작하지 못했습니다: ${err.message}`,
      recovery: '엔진 실행 파일 경로와 실행 권한을 확인하세요. 문제가 반복되면 앱을 다시 설치해 주세요.'
    }
    this.emit('event', errorEvent, null)
    // spawn 실패 후 'exit'가 아예 발생하지 않는 플랫폼/상황도 있을 수 있다 — handleExit을 기다리지 않고
    // 여기서 직접 상태를 리셋해 다음 probe/start의 ensureSpawned()가 재시도할 수 있게 한다. 이후 지연된
    // 'exit'가 그래도 도착하면 위 staleness guard(this.child !== child)가 걸려 이중 처리를 막는다.
    if (this.currentOutputPath) this.attemptPartialCleanup(this.currentOutputPath)
    this.child = null
    this.exitReason = null
    this.currentJobId = null
    this.currentOutputPath = null
  }

  private handleFd3Data(chunk: Buffer): void {
    let frames: IPCFrame[]
    try {
      frames = this.decoder.feed(chunk)
    } catch (err) {
      this.handleProtocolError(`fd3 프레이밍 오류: ${err instanceof Error ? err.message : String(err)}`)
      return
    }
    for (const frame of frames) {
      this.dispatchFrame(frame)
    }
  }

  private dispatchFrame(frame: IPCFrame): void {
    let event: EngineEvent
    try {
      const raw: unknown = JSON.parse(frame.header.toString('utf8'))
      // F5: raw JSON을 무검증 캐스팅하지 않는다 — 엔진 쪽 필드 누락/타입 오기재를 여기서 구조화된 오류로 잡는다.
      event = parseEngineEvent(raw)
    } catch (err) {
      const detail =
        err instanceof EventValidationError
          ? `이벤트 구조 검증 실패: ${err.message}`
          : `헤더 JSON 파싱 실패: ${err instanceof Error ? err.message : String(err)}`
      this.handleProtocolError(detail)
      return
    }

    // F5: job-scoped 이벤트(progress/preview/complete/cancelled, jobId 있는 warning/error)의 jobId가
    // 현재 추적 중인 job과 다르면 다른 job의 잔재(경합/프로토콜 버그로 뒤섞인 이벤트)로 간주해 렌더러에
    // 전달하지 않고 진단 로그로만 남긴다. metadata는 jobId=""(probe 응답, requestId로 매칭)라 검사 대상이 아니다.
    if ('jobId' in event && event.jobId && this.currentJobId && event.jobId !== this.currentJobId) {
      this.emit(
        'stderr-log',
        `[jobId 불일치 무시] 이벤트 type=${event.type} jobId=${event.jobId} != 현재 job=${this.currentJobId}`
      )
      return
    }

    if (event.type === 'complete' || event.type === 'cancelled' || event.type === 'error') {
      // job이 끝났다 — 대기 중인 cancel 에스컬레이션 타이머가 있다면 반드시 함께 정리한다.
      // 안 그러면 이 job이 알아서 끝난 뒤에도 오래된 타이머가 살아남아, 이후 재사용된 엔진 프로세스에서
      // 진행 중인 "다른" job을 뜬금없이 SIGTERM/SIGKILL할 위험이 있다(엔진 프로세스는 job 간에 재사용됨).
      this.clearCancelTimers()
      this.currentJobId = null
      this.currentOutputPath = null
    }

    this.emit('event', event, frame.payload.length > 0 ? frame.payload : null)
  }

  /** 프레이밍 desync/길이 초과 = 프로토콜 오류 → 사용자 오류 이벤트로 변환 + 엔진 강제 종료(재시작은 다음 probe/start가 담당) */
  private handleProtocolError(message: string): void {
    const errorEvent: EngineEvent = {
      version: 1,
      type: 'error',
      jobId: this.currentJobId ?? undefined,
      code: 'ipc_protocol_error',
      message: `IPC 프로토콜 오류: ${message}`,
      recovery: '엔진을 재시작합니다. 문제가 반복되면 앱을 다시 실행해 주세요.'
    }
    this.emit('event', errorEvent, null)
    this.exitReason = 'protocol-error'
    this.child?.kill('SIGKILL')
  }

  private handleExit(code: number | null, signal: NodeJS.Signals | null): void {
    this.clearCancelTimers()
    const exitReason = this.exitReason
    const jobIdAtExit = this.currentJobId
    const outputPathAtExit = this.currentOutputPath

    this.child = null
    this.exitReason = null
    this.currentJobId = null
    this.currentOutputPath = null

    this.emit('process-exit', { code, signal, expected: exitReason !== null })

    // F2: outputPathAtExit이 여전히 설정돼 있다는 것 자체가 "이 job이 자기 정리(catch(.cancelled)/실패
    // 경로의 partial 삭제)를 끝낼 시간을 얻지 못했을 수 있다"는 신호다 — dispatchFrame은 complete/
    // cancelled/error 중 어느 것이든 최종 이벤트를 받으면 이미 currentOutputPath를 null로 비운다.
    // 즉 exitReason과 무관하게(shutdown 강제 킬, cancel 에스컬레이션 SIGKILL, protocol-error, 진짜 crash
    // 전부) outputPathAtExit이 남아 있으면 정리를 시도해야 partial-*.mp4 잔재가 남지 않는다.
    if (outputPathAtExit) {
      this.attemptPartialCleanup(outputPathAtExit)
    }

    if (exitReason === 'cancel-forced') {
      // cancel 에스컬레이션이 SIGTERM/SIGKILL까지 갔다 — 정상 cancelled 이벤트를 받지 못했으므로
      // GUI가 "취소 중…"에 멈춰 있지 않도록 합성 cancelled 이벤트로 마무리해 준다.
      if (jobIdAtExit) {
        this.emit('event', { version: 1, type: 'cancelled', jobId: jobIdAtExit }, null)
      }
      return
    }
    if (exitReason === 'shutdown' || exitReason === 'protocol-error' || exitReason === 'spawn-error') {
      // shutdown: 앱 종료 중이라 렌더러에 추가로 알릴 필요 없음.
      // protocol-error/spawn-error: handleProtocolError/handleSpawnError가 이미 error 이벤트를 보낸 뒤
      // 이 종료를 유발했다(spawn-error는 대개 이 핸들러 전에 이미 자체적으로 상태를 리셋해 두므로
      // this.child !== child staleness guard에 걸려 실제로는 여기까지 잘 오지 않는다).
      return
    }

    // exitReason === null → 우리가 유발하지 않은 진짜 예기치 않은 종료(crash)
    this.emit('crash', { code, signal })
  }

  /** F2: 이 outputPath 소유의 partial-*.mp4를 전부 찾아 지운다(best-effort — 실패해도 종료 처리 자체는 막지 않음) */
  private attemptPartialCleanup(outputPath: string): void {
    for (const partialPath of findPartialFiles(outputPath)) {
      try {
        if (existsSync(partialPath)) unlinkSync(partialPath)
      } catch {
        // best-effort — 삭제 실패해도 크래시 처리 자체를 막지 않는다.
      }
    }
  }

  private scheduleCancelEscalation(): void {
    this.clearCancelTimers()
    const sigtermTimer = setTimeout(() => {
      // 3s 안에 cancelled 이벤트가 안 왔다 — 정상 종료가 아니라 우리가 강제로 죽인 것임을 표시해 둔다.
      this.exitReason = 'cancel-forced'
      this.child?.kill('SIGTERM')
      const sigkillTimer = setTimeout(() => {
        this.child?.kill('SIGKILL')
      }, CANCEL_SIGKILL_DELAY_MS)
      this.cancelTimers.push(sigkillTimer)
    }, CANCEL_SIGTERM_DELAY_MS)
    this.cancelTimers.push(sigtermTimer)
  }

  private clearCancelTimers(): void {
    for (const timer of this.cancelTimers) clearTimeout(timer)
    this.cancelTimers = []
  }

  private sendCommand<T extends EngineCommand>(command: T): void {
    if (!this.child?.stdin) {
      throw new Error('엔진 프로세스가 실행 중이 아닙니다')
    }
    ;(this.child.stdin as Writable).write(encodeJsonFrame(command))
  }
}
