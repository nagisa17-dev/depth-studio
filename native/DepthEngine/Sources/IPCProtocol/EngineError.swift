// 구조화 처리 오류 타입 — architecture.md §10. MediaIO/ModelRuntime/DepthPipeline이 공통으로 던진다.
import Foundation

/// 엔진 처리 오류 코드 (architecture.md §10 목록 + 리뷰 A5/A8/A11 확장분). GUI/CLI가 코드로 분기 처리한다.
public enum EngineErrorCode: String, Codable, Equatable, Sendable {
    case noVideoTrack = "no_video_track"
    case unsupportedPar = "unsupported_par"
    case unsupportedCodec = "unsupported_codec"
    case modelMissing = "model_missing"
    case modelChecksumMismatch = "model_checksum_mismatch"
    case modelLoadFailed = "model_load_failed"
    case modelOutputFormatUnexpected = "model_output_format_unexpected"
    case inferenceFailed = "inference_failed"
    case decodeFailed = "decode_failed"
    case encodeFailed = "encode_failed"
    case diskFull = "disk_full"
    case outputVerifyFailed = "output_verify_failed"
    case cancelled = "cancelled"
    /// HDR(PQ/HLG) 입력 명시 거부 (synthesis A5 — MVP 정책: 지원 대신 REJECT).
    case hdrUnsupported = "hdr_unsupported"
    /// 코드 불변식 위반(정상 경로라면 절대 발생하지 않아야 함) — release 빌드에서도 크래시 대신 이 코드로
    /// 구조화 보고한다 (리뷰 A11: append 규율 가드를 #if DEBUG precondition에서 전환).
    case internalInvariant = "internal_invariant"
    /// CLI catch 경계에서 EngineError가 아닌 임의 오류(AVFoundation/FileManager/PostProcessingError 등)를
    /// 감쌀 때 쓰는 최종 폴백 코드 (리뷰 A8).
    case unknownError = "unknown_error"
}

/// 구조화 처리 오류: `{code, messageKo, recovery, frameIndex?, pts?}` (architecture.md §10).
public struct EngineError: Error, Codable, Equatable, CustomStringConvertible, Sendable {
    public let code: EngineErrorCode
    public let messageKo: String
    public let recovery: String
    public let frameIndex: Int?
    public let pts: Double?

    public init(code: EngineErrorCode, messageKo: String, recovery: String, frameIndex: Int? = nil, pts: Double? = nil) {
        self.code = code
        self.messageKo = messageKo
        self.recovery = recovery
        self.frameIndex = frameIndex
        self.pts = pts
    }

    public var description: String {
        var text = "[\(code.rawValue)] \(messageKo) (복구: \(recovery))"
        if let frameIndex { text += " frame=\(frameIndex)" }
        if let pts { text += " pts=\(pts)s" }
        return text
    }

    /// CLI/IPC 공통 오류 catch 경계용 정규화 헬퍼 (리뷰 A8). 이미 `EngineError`면 그대로 통과시키고,
    /// AVFoundation/FileManager/PostProcessingError 등 그 외 모든 오류는 `.unknownError`로 감싼다 —
    /// "ANY non-EngineError를 출력 전에 EngineError로 변환한다"는 계약을 한 곳에서 강제한다.
    public static func wrapping(_ error: Error) -> EngineError {
        if let engineError = error as? EngineError {
            return engineError
        }
        // 이 코드베이스의 내부 오류 타입(FixtureWriterError/OutputValidatorError/PostProcessingError/
        // IPCCodecError 등)은 대부분 CustomStringConvertible만 구현하고 LocalizedError는 구현하지 않는다.
        // `error.localizedDescription`은 LocalizedError를 구현하지 않은 타입에는 그 설명을 전혀 반영하지
        // 않고 일반적인 NSError 브리징 문구("The operation couldn't be completed...")로 떨어진다 — 실측으로
        // 확인. `String(describing:)`은 CustomStringConvertible의 description을 그대로 사용하므로 이쪽이
        // 실제로 유용한 진단 메시지를 보존한다.
        return EngineError(
            code: .unknownError,
            messageKo: "예상치 못한 오류가 발생했습니다: \(String(describing: error))",
            recovery: "문제가 반복되면 로그를 확인하고 다시 시도하세요."
        )
    }
}
