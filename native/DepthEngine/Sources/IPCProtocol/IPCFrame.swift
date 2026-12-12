// IPC 프레임 데이터 모델·크기 상한·코덱 오류 타입
import Foundation

/// 디코딩된 완전한 IPC 프레임 (헤더 JSON + 선택적 바이너리 페이로드)
public struct IPCFrame: Equatable {
    public let header: Data
    public let payload: Data

    public init(header: Data, payload: Data) {
        self.header = header
        self.payload = payload
    }
}

/// 프레이밍 크기 상한 — 디코더가 본문을 할당하기 전에 검증한다
public enum IPCLimits {
    public static let maxHeaderBytes = 1 * 1024 * 1024
    public static let maxPayloadBytes = 32 * 1024 * 1024
}

/// IPC 프레이밍 코덱 오류
public enum IPCCodecError: Error, Equatable {
    case headerTooLarge(Int)
    case payloadTooLarge(Int)
    case malformedLength
}
