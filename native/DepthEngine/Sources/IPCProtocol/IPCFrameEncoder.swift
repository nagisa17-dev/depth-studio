// IPC 프레임 인코더 — 길이 프리픽스 바이너리 프레이밍 생성
import Foundation

public struct IPCFrameEncoder {
    /// header/payload를 "uint32 BE headerLength · header · uint32 BE payloadLength · payload" 형식으로 직렬화한다.
    public static func encode(header: Data, payload: Data) -> Data {
        var out = Data(capacity: 4 + header.count + 4 + payload.count)
        out.append(bigEndianBytes(UInt32(header.count)))
        out.append(header)
        out.append(bigEndianBytes(UInt32(payload.count)))
        out.append(payload)
        return out
    }

    private static func bigEndianBytes(_ value: UInt32) -> Data {
        var bigEndianValue = value.bigEndian
        return Data(bytes: &bigEndianValue, count: MemoryLayout<UInt32>.size)
    }
}
