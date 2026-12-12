// depthmedia:// 커스텀 프로토콜 — electron_architecture.md §2 (A8). renderer는 절대경로를 절대 받지 않는다.
// 토큰 Map 자체의 소유·발급/폐기 로직은 token-registry.ts로 옮겼다(F13 — main/index.ts도 같은 레지스트리를
// 공유해 폐기를 배선해야 하므로). 여기서는 프로토콜 핸들러 배선 + 기존 호출부 호환용 얇은 재노출만 담당한다.
import { createReadStream, statSync } from 'node:fs'
import { Readable } from 'node:stream'
import { protocol } from 'electron'
import { parseRangeHeader } from './range-parser'
import { mintToken, resolveToken } from './token-registry'

export const DEPTH_MEDIA_SCHEME = 'depthmedia'

/** app.whenReady() 이전에 반드시 호출해야 한다 (Electron 요구사항) */
export function registerDepthMediaSchemePrivileges(): void {
  protocol.registerSchemesAsPrivileged([
    {
      scheme: DEPTH_MEDIA_SCHEME,
      privileges: {
        standard: true,
        secure: true,
        supportFetchAPI: true,
        stream: true,
        bypassCSP: false,
        corsEnabled: false
      }
    }
  ])
}

/** 절대경로에 대한 1회성 토큰을 발급한다. 호출부는 반드시 사전에 경로를 검증한 상태여야 한다. */
export function mintDepthMediaToken(absolutePath: string): string {
  return mintToken(absolutePath)
}

export function resolveDepthMediaToken(token: string): string | undefined {
  return resolveToken(token)
}

async function handleDepthMediaRequest(request: Request): Promise<Response> {
  const url = new URL(request.url)
  const token = url.hostname
  const absolutePath = resolveDepthMediaToken(token)

  if (!absolutePath) {
    return new Response('Not Found', { status: 404 })
  }

  let fileSize: number
  try {
    fileSize = statSync(absolutePath).size
  } catch {
    return new Response('Not Found', { status: 404 })
  }

  const rangeHeader = request.headers.get('range')
  const range = parseRangeHeader(rangeHeader, fileSize)

  const headers: Record<string, string> = {
    'Content-Type': 'video/mp4',
    'Accept-Ranges': 'bytes'
  }

  if (range) {
    headers['Content-Range'] = `bytes ${range.start}-${range.end}/${fileSize}`
    headers['Content-Length'] = String(range.end - range.start + 1)
    const nodeStream = createReadStream(absolutePath, { start: range.start, end: range.end })
    return new Response(Readable.toWeb(nodeStream) as ReadableStream, { status: 206, headers })
  }

  headers['Content-Length'] = String(fileSize)
  const nodeStream = createReadStream(absolutePath)
  return new Response(Readable.toWeb(nodeStream) as ReadableStream, { status: 200, headers })
}

/** app.whenReady() 이후 호출한다 */
export function setupDepthMediaProtocol(): void {
  protocol.handle(DEPTH_MEDIA_SCHEME, handleDepthMediaRequest)
}
