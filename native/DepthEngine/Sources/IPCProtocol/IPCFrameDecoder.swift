// IPC 프레임 디코더 — 조각난 스트림을 누적해 완전한 프레임으로 복원하는 증분 상태 머신
import Foundation

public final class IPCFrameDecoder {
    private enum Stage {
        case headerLength
        case headerBody(length: Int)
        case payloadLength
        case payloadBody(length: Int)
    }

    private var buffer = Data()
    private var stage: Stage = .headerLength
    private var pendingHeader: Data?

    public init() {}

    /// 청크를 내부 버퍼에 누적하고, 이번 호출로 완성된 프레임을 순서대로 반환한다.
    /// 미완성 프레임의 상태는 다음 feed 호출까지 그대로 유지된다.
    public func feed(_ chunk: Data) throws -> [IPCFrame] {
        buffer.append(chunk)
        var frames: [IPCFrame] = []

        parseLoop: while true {
            switch stage {
            case .headerLength:
                guard buffer.count >= 4 else { break parseLoop }
                let length = try Self.readLength(buffer)
                // 캡을 먼저 검증한다 — 헤더 본문 버퍼는 아직 할당하지 않는다.
                guard length <= IPCLimits.maxHeaderBytes else {
                    throw IPCCodecError.headerTooLarge(length)
                }
                buffer.removeFirst(4)
                stage = .headerBody(length: length)

            case .headerBody(let length):
                guard buffer.count >= length else { break parseLoop }
                pendingHeader = Data(buffer.prefix(length))
                buffer.removeFirst(length)
                stage = .payloadLength

            case .payloadLength:
                guard buffer.count >= 4 else { break parseLoop }
                let length = try Self.readLength(buffer)
                guard length <= IPCLimits.maxPayloadBytes else {
                    throw IPCCodecError.payloadTooLarge(length)
                }
                buffer.removeFirst(4)
                stage = .payloadBody(length: length)

            case .payloadBody(let length):
                guard buffer.count >= length else { break parseLoop }
                let payload = length == 0 ? Data() : Data(buffer.prefix(length))
                buffer.removeFirst(length)
                guard let header = pendingHeader else {
                    throw IPCCodecError.malformedLength
                }
                frames.append(IPCFrame(header: header, payload: payload))
                pendingHeader = nil
                stage = .headerLength
            }
        }

        return frames
    }

    /// 버퍼가 정확히 프레임 경계(대기 중인 부분 데이터 없음)에 있는지 확인한다.
    /// false면 스트림이 프레임 중간에서 끊긴 것 — partial EOF = 프로토콜 오류로 취급한다.
    public func assertAtBoundary() -> Bool {
        if case .headerLength = stage, buffer.isEmpty {
            return true
        }
        return false
    }

    /// 버퍼 선두 4바이트를 big-endian uint32 길이로 읽는다. 호출부가 count>=4를 보장한다.
    private static func readLength(_ data: Data) throws -> Int {
        guard data.count >= 4 else { throw IPCCodecError.malformedLength }
        let start = data.startIndex
        let b0 = UInt32(data[start])
        let b1 = UInt32(data[data.index(start, offsetBy: 1)])
        let b2 = UInt32(data[data.index(start, offsetBy: 2)])
        let b3 = UInt32(data[data.index(start, offsetBy: 3)])
        let value = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        return Int(value)
    }
}
