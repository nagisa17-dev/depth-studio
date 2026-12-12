// IPC 프레이밍 인코더/증분 디코더 — Swift native/DepthEngine/Sources/IPCProtocol와 대칭
// 포맷: uint32 BE headerLength | JSON header(UTF-8) | uint32 BE payloadLength | payload
import type { Buffer as NodeBuffer } from 'node:buffer'

/** 프레이밍 크기 상한 — 디코더가 본문을 버퍼링하기 전에 검증한다 (Swift IPCLimits와 동일 값) */
export const IPC_LIMITS = {
  maxHeaderBytes: 1 * 1024 * 1024,
  maxPayloadBytes: 32 * 1024 * 1024
} as const

export type IPCCodecErrorKind = 'header-too-large' | 'payload-too-large' | 'malformed-length'

/** IPC 프레이밍 코덱 오류 — Swift IPCCodecError와 대칭 */
export class IPCCodecError extends Error {
  readonly kind: IPCCodecErrorKind
  readonly value?: number

  constructor(kind: IPCCodecErrorKind, value?: number) {
    super(`IPC codec error: ${kind}${value !== undefined ? ` (${value})` : ''}`)
    this.name = 'IPCCodecError'
    this.kind = kind
    this.value = value
  }
}

/** 디코딩된 완전한 IPC 프레임 (헤더 JSON bytes + 선택적 바이너리 페이로드) */
export interface IPCFrame {
  header: NodeBuffer
  payload: NodeBuffer
}

function bigEndianLength(value: number): NodeBuffer {
  const out = Buffer.alloc(4)
  out.writeUInt32BE(value, 0)
  return out
}

/** header/payload를 길이 프리픽스 프레임으로 직렬화한다 */
export function encodeFrame(header: NodeBuffer, payload: NodeBuffer = Buffer.alloc(0)): NodeBuffer {
  return Buffer.concat([bigEndianLength(header.length), header, bigEndianLength(payload.length), payload])
}

/** JSON 헤더 객체를 UTF-8로 직렬화해 프레임으로 인코딩하는 편의 함수 */
export function encodeJsonFrame(headerObject: unknown, payload: NodeBuffer = Buffer.alloc(0)): NodeBuffer {
  return encodeFrame(Buffer.from(JSON.stringify(headerObject), 'utf8'), payload)
}

/** 헤더 JSON에서 type 필드만 미리 읽는다 — Swift TypeField.peekType과 대칭 */
export function peekType(header: NodeBuffer): string {
  const parsed: unknown = JSON.parse(header.toString('utf8'))
  if (typeof parsed !== 'object' || parsed === null || typeof (parsed as { type?: unknown }).type !== 'string') {
    throw new IPCCodecError('malformed-length')
  }
  return (parsed as { type: string }).type
}

type Stage =
  | { kind: 'header-length' }
  | { kind: 'header-body'; length: number }
  | { kind: 'payload-length' }
  | { kind: 'payload-body'; length: number }

function readLength(buffer: NodeBuffer): number {
  if (buffer.length < 4) {
    throw new IPCCodecError('malformed-length')
  }
  return buffer.readUInt32BE(0)
}

/** 조각난 스트림을 누적해 완전한 프레임으로 복원하는 증분 상태 머신 — Swift IPCFrameDecoder와 대칭 */
export class IPCFrameDecoder {
  private buffer: NodeBuffer = Buffer.alloc(0)
  private stage: Stage = { kind: 'header-length' }
  private pendingHeader: NodeBuffer | null = null

  /** 청크를 내부 버퍼에 누적하고, 이번 호출로 완성된 프레임을 순서대로 반환한다 */
  feed(chunk: NodeBuffer): IPCFrame[] {
    this.buffer = this.buffer.length === 0 ? chunk : Buffer.concat([this.buffer, chunk])
    const frames: IPCFrame[] = []

    for (;;) {
      if (this.stage.kind === 'header-length') {
        if (this.buffer.length < 4) break
        const length = readLength(this.buffer)
        // 캡을 먼저 검증한다 — 헤더 본문 버퍼는 아직 할당하지 않는다
        if (length > IPC_LIMITS.maxHeaderBytes) {
          throw new IPCCodecError('header-too-large', length)
        }
        this.buffer = this.buffer.subarray(4)
        this.stage = { kind: 'header-body', length }
      } else if (this.stage.kind === 'header-body') {
        const { length } = this.stage
        if (this.buffer.length < length) break
        this.pendingHeader = Buffer.from(this.buffer.subarray(0, length))
        this.buffer = this.buffer.subarray(length)
        this.stage = { kind: 'payload-length' }
      } else if (this.stage.kind === 'payload-length') {
        if (this.buffer.length < 4) break
        const length = readLength(this.buffer)
        if (length > IPC_LIMITS.maxPayloadBytes) {
          throw new IPCCodecError('payload-too-large', length)
        }
        this.buffer = this.buffer.subarray(4)
        this.stage = { kind: 'payload-body', length }
      } else {
        const { length } = this.stage
        if (this.buffer.length < length) break
        const payload = length === 0 ? Buffer.alloc(0) : Buffer.from(this.buffer.subarray(0, length))
        this.buffer = this.buffer.subarray(length)
        if (this.pendingHeader === null) {
          throw new IPCCodecError('malformed-length')
        }
        frames.push({ header: this.pendingHeader, payload })
        this.pendingHeader = null
        this.stage = { kind: 'header-length' }
      }
    }

    return frames
  }

  /** 버퍼가 정확히 프레임 경계(대기 중인 부분 데이터 없음)에 있는지 확인한다.
   *  false면 스트림이 프레임 중간에서 끊긴 것 — partial EOF = 프로토콜 오류로 취급한다. */
  assertAtBoundary(): boolean {
    return this.stage.kind === 'header-length' && this.buffer.length === 0
  }
}
