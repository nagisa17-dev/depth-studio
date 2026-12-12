// ipc-codec 테스트 — (a) 프레임 roundtrip (b) 청크 분할 퍼즈(시드 고정) (c) 크기 상한 즉시 거부
import { describe, expect, it } from 'vitest'
import {
  encodeFrame,
  encodeJsonFrame,
  IPC_LIMITS,
  IPCCodecError,
  IPCFrameDecoder,
  peekType,
  type IPCFrame
} from '../../src/main/ipc-codec'

// mulberry32 — 결정론적 시드 기반 PRNG. 외부 의존성 없이 재현 가능한 퍼즈 입력을 만든다.
function mulberry32(seed: number): () => number {
  let a = seed >>> 0
  return () => {
    a |= 0
    a = (a + 0x6d2b79f5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

function randInt(rng: () => number, min: number, max: number): number {
  return min + Math.floor(rng() * (max - min + 1))
}

function randomBytes(rng: () => number, length: number): Buffer {
  const buf = Buffer.alloc(length)
  for (let i = 0; i < length; i++) buf[i] = randInt(rng, 0, 255)
  return buf
}

function generateFrames(rng: () => number, count: number): IPCFrame[] {
  const frames: IPCFrame[] = []
  for (let i = 0; i < count; i++) {
    const header = Buffer.from(
      JSON.stringify({
        version: 1,
        type: 'progress',
        jobId: `job-${i}`,
        phase: 'inference',
        completed: i,
        total: count,
        inferenceFps: rng() * 60,
        outputFps: 30,
        etaSeconds: rng() * 100
      }),
      'utf8'
    )
    // 0바이트 payload도 섞는다 — 커맨드 프레임(probe/cancel/shutdown)은 항상 빈 payload다.
    const payloadLength = i % 5 === 0 ? 0 : randInt(rng, 0, 500)
    frames.push({ header, payload: randomBytes(rng, payloadLength) })
  }
  return frames
}

/** 인코딩된 스트림을 프레임 경계와 무관한 임의 길이(1~37바이트)로 잘게 쪼갠다 */
function splitRandomly(rng: () => number, buffer: Buffer): Buffer[] {
  const chunks: Buffer[] = []
  let offset = 0
  while (offset < buffer.length) {
    const remaining = buffer.length - offset
    const size = randInt(rng, 1, Math.min(37, remaining))
    chunks.push(Buffer.from(buffer.subarray(offset, offset + size)))
    offset += size
  }
  return chunks
}

describe('encodeFrame / IPCFrameDecoder roundtrip', () => {
  it('단일 프레임을 한 번에 feed하면 그대로 복원된다', () => {
    const header = Buffer.from(JSON.stringify({ version: 1, type: 'ready' }), 'utf8')
    const payload = Buffer.alloc(0)
    const encoded = encodeFrame(header, payload)

    const decoder = new IPCFrameDecoder()
    const frames = decoder.feed(encoded)

    expect(frames.length).toBe(1)
    expect(frames[0].header.equals(header)).toBe(true)
    expect(frames[0].payload.equals(payload)).toBe(true)
    expect(decoder.assertAtBoundary()).toBe(true)
  })

  it('실제 프로토콜 형태(StartCommand/ProgressEvent/바이너리 preview)를 왕복한다', () => {
    const startHeader = {
      version: 1,
      type: 'start',
      jobId: 'job-1',
      inputPath: '/tmp/in.mp4',
      outputPath: '/tmp/out.mp4',
      settings: { fps: 30, maxSide: 768, style: 'gray', invert: false, smoothing: 0.35, previewFps: 5 }
    }
    const previewPayload = Buffer.from([0xff, 0xd8, 0xff, 0xd9]) // 최소 JPEG SOI/EOI 마커
    const previewHeader = { version: 1, type: 'preview', jobId: 'job-1' }

    const stream = Buffer.concat([
      encodeJsonFrame(startHeader),
      encodeJsonFrame(previewHeader, previewPayload)
    ])

    const decoder = new IPCFrameDecoder()
    const frames = decoder.feed(stream)

    expect(frames.length).toBe(2)
    expect(JSON.parse(frames[0].header.toString('utf8'))).toEqual(startHeader)
    expect(frames[0].payload.length).toBe(0)
    expect(peekType(frames[1].header)).toBe('preview')
    expect(frames[1].payload.equals(previewPayload)).toBe(true)
    expect(decoder.assertAtBoundary()).toBe(true)
  })

  it('여러 프레임이 한 청크에 연달아 있어도 순서대로 전부 복원한다', () => {
    const rng = mulberry32(7)
    const originalFrames = generateFrames(rng, 10)
    const encoded = Buffer.concat(originalFrames.map((f) => encodeFrame(f.header, f.payload)))

    const decoder = new IPCFrameDecoder()
    const decoded = decoder.feed(encoded)

    expect(decoded.length).toBe(originalFrames.length)
    decoded.forEach((frame, i) => {
      expect(frame.header.equals(originalFrames[i].header)).toBe(true)
      expect(frame.payload.equals(originalFrames[i].payload)).toBe(true)
    })
    expect(decoder.assertAtBoundary()).toBe(true)
  })
})

describe('IPCFrameDecoder 청크 분할 퍼즈 (시드 고정)', () => {
  for (const seed of [1, 2, 42, 12345]) {
    it(`seed=${seed}: 청크 경계가 프레임 경계와 어긋나도 원본 프레임을 정확히 복원한다`, () => {
      const rng = mulberry32(seed)
      const originalFrames = generateFrames(rng, 30)
      const encoded = Buffer.concat(originalFrames.map((f) => encodeFrame(f.header, f.payload)))
      const chunks = splitRandomly(rng, encoded)

      // 프레임 수보다 청크 수가 훨씬 많아야 "실제로 쪼개짐"을 검증하는 테스트가 된다.
      expect(chunks.length).toBeGreaterThan(originalFrames.length)

      const decoder = new IPCFrameDecoder()
      const decoded: IPCFrame[] = []
      for (const chunk of chunks) {
        // 매 feed 호출 사이 미완성 프레임 상태가 유지되는지도 함께 검증(중간에 assertAtBoundary가 false일 수 있음)
        decoded.push(...decoder.feed(chunk))
      }

      expect(decoded.length).toBe(originalFrames.length)
      for (let i = 0; i < originalFrames.length; i++) {
        expect(decoded[i].header.equals(originalFrames[i].header)).toBe(true)
        expect(decoded[i].payload.equals(originalFrames[i].payload)).toBe(true)
      }
      expect(decoder.assertAtBoundary()).toBe(true)
    })
  }

  it('프레임 중간에서 스트림이 끊기면 assertAtBoundary가 false를 반환한다 (partial EOF 감지)', () => {
    const rng = mulberry32(99)
    const [frame] = generateFrames(rng, 1)
    const encoded = encodeFrame(frame.header, frame.payload)
    const truncated = encoded.subarray(0, encoded.length - 1)

    const decoder = new IPCFrameDecoder()
    const decoded = decoder.feed(truncated)

    expect(decoded.length).toBe(0)
    expect(decoder.assertAtBoundary()).toBe(false)
  })
})

describe('크기 상한 — 본문을 버퍼링하기 전에 길이만으로 즉시 거부', () => {
  it('header 길이가 1MiB를 넘으면 header 바이트를 기다리지 않고 거부한다', () => {
    const decoder = new IPCFrameDecoder()
    const lenBuf = Buffer.alloc(4)
    lenBuf.writeUInt32BE(IPC_LIMITS.maxHeaderBytes + 1, 0)

    let caught: unknown
    try {
      decoder.feed(lenBuf)
    } catch (err) {
      caught = err
    }

    expect(caught).toBeInstanceOf(IPCCodecError)
    expect((caught as IPCCodecError).kind).toBe('header-too-large')
    expect((caught as IPCCodecError).value).toBe(IPC_LIMITS.maxHeaderBytes + 1)
  })

  it('payload 길이가 32MiB를 넘으면 payload 바이트를 단 1바이트도 기다리지 않고 거부한다', () => {
    const decoder = new IPCFrameDecoder()
    const header = Buffer.from(JSON.stringify({ version: 1, type: 'ping' }), 'utf8')
    const headerLenBuf = Buffer.alloc(4)
    headerLenBuf.writeUInt32BE(header.length, 0)
    const payloadLenBuf = Buffer.alloc(4)
    payloadLenBuf.writeUInt32BE(IPC_LIMITS.maxPayloadBytes + 1, 0)
    // 실제 32MiB+1 바이트짜리 payload는 절대 만들지 않는다 — 길이 헤더만으로 즉시 거부되어야
    // "본문 버퍼링 전에 검증"이라는 요구사항이 성립한다.
    const prefix = Buffer.concat([headerLenBuf, header, payloadLenBuf])

    let caught: unknown
    try {
      decoder.feed(prefix)
    } catch (err) {
      caught = err
    }

    expect(caught).toBeInstanceOf(IPCCodecError)
    expect((caught as IPCCodecError).kind).toBe('payload-too-large')
    expect((caught as IPCCodecError).value).toBe(IPC_LIMITS.maxPayloadBytes + 1)
  })

  it('정확히 상한값(경계값)은 거부하지 않는다', () => {
    const decoder = new IPCFrameDecoder()
    const header = Buffer.alloc(IPC_LIMITS.maxHeaderBytes)
    header.write('{"version":1,"type":"ping"}')
    const encoded = encodeFrame(header, Buffer.alloc(0))
    const frames = decoder.feed(encoded)
    expect(frames.length).toBe(1)
  })
})

describe('peekType', () => {
  it('헤더 JSON에서 type 필드를 미리 읽는다', () => {
    const header = Buffer.from(JSON.stringify({ version: 1, type: 'progress', jobId: 'x' }), 'utf8')
    expect(peekType(header)).toBe('progress')
  })

  it('type 필드가 없으면 오류를 던진다', () => {
    const header = Buffer.from(JSON.stringify({ version: 1 }), 'utf8')
    expect(() => peekType(header)).toThrow(IPCCodecError)
  })

  it('JSON이 아니면 오류를 던진다', () => {
    const header = Buffer.from('not json', 'utf8')
    expect(() => peekType(header)).toThrow()
  })
})
