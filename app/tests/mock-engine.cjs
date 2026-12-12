#!/usr/bin/env node
// Depth-engine 목(mock) — Swift 엔진의 --ipc-fd 프로토콜을 흉내내는 테스트 전용 스크립트.
// Phase 2(native/)의 --ipc-fd 모드가 아직 구현되지 않아, EngineSupervisor의 런타임 검증은 전부 이 스크립트로 한다.
// Playwright e2e에서 DEPTH_ENGINE_PATH=tests/mock-engine.cjs로 지정되어 EngineSupervisor가 그대로 spawn한다.
// 프레이밍은 src/main/ipc-codec.ts와 동일한 스펙(uint32 BE len | header | uint32 BE len | payload)을
// 이 스크립트 안에서 독립적으로 구현한다(컴파일된 TS 산출물에 의존하지 않고 plain node로 바로 실행되어야 하므로).
'use strict'

const fs = require('node:fs')

const PROGRESS_STEPS = 5
const STEP_DELAY_MS = 120

// fd 3 = main(EngineSupervisor)이 stdio ['pipe','pipe','pipe','pipe']로 spawn하며 연 이벤트 전용 파이프.
const eventsOut = fs.createWriteStream(null, { fd: 3 })

/** @param {Record<string, unknown>} headerObject @param {Buffer} [payload] */
function writeFrame(headerObject, payload) {
  const headerBuf = Buffer.from(JSON.stringify(headerObject), 'utf8')
  const payloadBuf = payload || Buffer.alloc(0)
  const headerLen = Buffer.alloc(4)
  headerLen.writeUInt32BE(headerBuf.length, 0)
  const payloadLen = Buffer.alloc(4)
  payloadLen.writeUInt32BE(payloadBuf.length, 0)
  eventsOut.write(Buffer.concat([headerLen, headerBuf, payloadLen, payloadBuf]))
}

function logStderr(message) {
  process.stderr.write(`[mock-engine] ${message}\n`)
}

// 최소 유효 JPEG(1x1, SOI~EOI 완전한 마커 구조) — preview payload용 고정 바이트.
// base64는 이 스크립트 내부에서 바이트를 구성하는 데만 쓰인다(실제 IPC 프레임 payload는 raw binary).
const TINY_JPEG_BASE64 =
  '/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAj/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAX/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCdABmX/9k='
const TINY_JPEG = Buffer.from(TINY_JPEG_BASE64, 'base64')

/** @type {NodeJS.Timeout[]} */
let activeTimers = []
function clearActiveTimers() {
  for (const timer of activeTimers) clearTimeout(timer)
  activeTimers = []
}

/** start 커맨드 수신 후: metadata -> N x progress -> 2 x preview -> complete 순으로 지연 방출한다. */
function runStartSequence(command) {
  clearActiveTimers()
  const jobId = command.jobId
  let step = 0

  function emitMetadata() {
    writeFrame({
      version: 1,
      type: 'metadata',
      jobId,
      durationSeconds: 5,
      width: 640,
      height: 360,
      rotationDegrees: 0,
      sourceFps: 30,
      codec: 'h264'
    })
    scheduleNext(emitProgress)
  }

  function emitProgress() {
    step += 1
    writeFrame({
      version: 1,
      type: 'progress',
      jobId,
      phase: 'inference',
      // F8: completed/total은 레거시 별칭(outputCompleted와 동일값) — uniqueCompleted/outputCompleted가
      // 이제 필수 필드다(event-validator.ts가 강제). 이 mock은 고유/출력 구분이 없는 합성 진행률이라 둘 다
      // 같은 값을 쓴다(실제 엔진의 "completed == outputCompleted" 불변식과 동일한 모양).
      completed: step,
      total: PROGRESS_STEPS,
      uniqueCompleted: step,
      outputCompleted: step,
      inferenceFps: 35 + step, // 가짜 수치(테스트용) — 실측 아님
      outputFps: 30,
      etaSeconds: Math.max(0, (PROGRESS_STEPS - step) * (STEP_DELAY_MS / 1000))
    })
    if (step < PROGRESS_STEPS) {
      scheduleNext(emitProgress)
    } else {
      scheduleNext(() => emitPreview(1))
    }
  }

  function emitPreview(n) {
    writeFrame({ version: 1, type: 'preview', jobId }, TINY_JPEG)
    if (n < 2) {
      scheduleNext(() => emitPreview(n + 1))
    } else {
      scheduleNext(emitComplete)
    }
  }

  function emitComplete() {
    writeFrame({
      version: 1,
      type: 'complete',
      jobId,
      outputPath: command.outputPath,
      uniqueFramesInferred: PROGRESS_STEPS,
      outputFrames: PROGRESS_STEPS,
      elapsedSeconds: ((PROGRESS_STEPS + 3) * STEP_DELAY_MS) / 1000
    })
  }

  function scheduleNext(fn) {
    const timer = setTimeout(fn, STEP_DELAY_MS)
    activeTimers.push(timer)
  }

  logStderr(`start 수신 jobId=${jobId} inputPath=${command.inputPath}`)
  scheduleNext(emitMetadata)
}

function handleCommand(command) {
  if (command.type === 'start') {
    runStartSequence(command)
  } else if (command.type === 'cancel') {
    clearActiveTimers()
    logStderr(`cancel 수신 jobId=${command.jobId}`)
    writeFrame({ version: 1, type: 'cancelled', jobId: command.jobId })
  } else if (command.type === 'shutdown') {
    logStderr('shutdown 수신 — 종료')
    process.exit(0)
  }
  // probe/ping은 이 mock에서 의도적으로 처리하지 않는다(GUI 테스트 훅이 probe를 우회한다).
}

// ---- stdin 커맨드 프레임 디코더 — 청크가 프레임 경계와 어긋날 수 있으므로 누적 버퍼로 처리한다 ----
let stdinBuffer = Buffer.alloc(0)

function drainCommandFrames() {
  for (;;) {
    if (stdinBuffer.length < 4) return
    const headerLen = stdinBuffer.readUInt32BE(0)
    if (stdinBuffer.length < 4 + headerLen + 4) return
    const header = stdinBuffer.subarray(4, 4 + headerLen)
    const payloadLenOffset = 4 + headerLen
    const payloadLen = stdinBuffer.readUInt32BE(payloadLenOffset)
    const frameEnd = payloadLenOffset + 4 + payloadLen
    if (stdinBuffer.length < frameEnd) return
    stdinBuffer = stdinBuffer.subarray(frameEnd)
    handleCommand(JSON.parse(header.toString('utf8')))
  }
}

process.stdin.on('data', (chunk) => {
  stdinBuffer = stdinBuffer.length === 0 ? chunk : Buffer.concat([stdinBuffer, chunk])
  drainCommandFrames()
})

process.on('uncaughtException', (err) => {
  logStderr(`uncaughtException: ${err && err.stack ? err.stack : String(err)}`)
  process.exit(1)
})

// 테스트 전용 — Playwright 스모크 테스트가 "고아 프로세스 없음"을 검증할 수 있도록 자신의 PID를 파일에 남긴다.
// 실제 배포에는 존재하지 않을 환경변수이므로 프로덕션 경로에는 영향이 없다.
if (process.env.MOCK_ENGINE_PID_FILE) {
  try {
    fs.writeFileSync(process.env.MOCK_ENGINE_PID_FILE, String(process.pid))
  } catch (err) {
    logStderr(`PID 파일 기록 실패: ${err}`)
  }
}

logStderr('기동 — ready 전송')
writeFrame({ version: 1, type: 'ready' })
