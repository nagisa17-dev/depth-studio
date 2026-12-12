// 엔진 → GUI 이벤트 메시지 타입 (ready/metadata/progress/preview/warning/log/complete/cancelled/error/pong)
import Foundation

public struct ReadyEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "ready"

    public init() {}
}

public struct MetadataEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "metadata"
    public var jobId: String
    public var durationSeconds: Double
    public var width: Int
    public var height: Int
    public var rotationDegrees: Int
    public var sourceFps: Double
    public var codec: String
    /// ProbeCommand.requestId를 그대로 되돌려준다 — GUI가 여러 probe 요청 중 이 응답이 어느 것에
    /// 대응하는지 정확히 상관시킬 수 있게 한다 (F9).
    public var requestId: String?

    public init(
        jobId: String,
        durationSeconds: Double,
        width: Int,
        height: Int,
        rotationDegrees: Int,
        sourceFps: Double,
        codec: String,
        requestId: String? = nil
    ) {
        self.jobId = jobId
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.rotationDegrees = rotationDegrees
        self.sourceFps = sourceFps
        self.codec = codec
        self.requestId = requestId
    }
}

public struct ProgressEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "progress"
    public var jobId: String
    /// "processing"(추론 루프) | "finalizing"(encoder.finish 진입~finishWriting) | "verifying"(출력 검증) (F7).
    public var phase: String
    /// 레거시 별칭 — outputCompleted와 항상 같은 값(하위 호환 유지). 새 코드는 uniqueCompleted/outputCompleted를 쓴다.
    public var completed: Int
    public var total: Int
    /// 고유(추론) 프레임 진행 — 소스 24/25fps처럼 출력보다 적은 고유 추론이 필요한 입력에서 outputCompleted와 달라진다 (F8).
    public var uniqueCompleted: Int
    /// 출력 프레임 진행(복제 포함) — completed와 동일값.
    public var outputCompleted: Int
    public var inferenceFps: Double
    public var outputFps: Double
    public var etaSeconds: Double

    public init(
        jobId: String,
        phase: String,
        completed: Int,
        total: Int,
        uniqueCompleted: Int,
        outputCompleted: Int,
        inferenceFps: Double,
        outputFps: Double,
        etaSeconds: Double
    ) {
        self.jobId = jobId
        self.phase = phase
        self.completed = completed
        self.total = total
        self.uniqueCompleted = uniqueCompleted
        self.outputCompleted = outputCompleted
        self.inferenceFps = inferenceFps
        self.outputFps = outputFps
        self.etaSeconds = etaSeconds
    }
}

/// preview 이벤트 헤더 — 실제 JPEG 바이트는 이 구조체가 아니라 같은 프레임의 payload로 전달된다.
public struct PreviewEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "preview"
    public var jobId: String

    public init(jobId: String) {
        self.jobId = jobId
    }
}

public struct WarningEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "warning"
    public var jobId: String?
    public var code: String
    public var message: String

    public init(jobId: String? = nil, code: String, message: String) {
        self.jobId = jobId
        self.code = code
        self.message = message
    }
}

public struct LogEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "log"
    public var level: String
    public var message: String

    public init(level: String, message: String) {
        self.level = level
        self.message = message
    }
}

public struct CompleteEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "complete"
    public var jobId: String
    public var outputPath: String
    public var uniqueFramesInferred: Int
    public var outputFrames: Int
    public var elapsedSeconds: Double

    public init(
        jobId: String,
        outputPath: String,
        uniqueFramesInferred: Int,
        outputFrames: Int,
        elapsedSeconds: Double
    ) {
        self.jobId = jobId
        self.outputPath = outputPath
        self.uniqueFramesInferred = uniqueFramesInferred
        self.outputFrames = outputFrames
        self.elapsedSeconds = elapsedSeconds
    }
}

public struct CancelledEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "cancelled"
    public var jobId: String

    public init(jobId: String) {
        self.jobId = jobId
    }
}

public struct ErrorEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "error"
    public var jobId: String?
    public var code: String
    public var message: String
    public var recovery: String
    /// probe 실패 시 ProbeCommand.requestId를 그대로 되돌려준다 (F9). job-scoped 오류는 jobId로 이미 상관되므로 보통 nil.
    public var requestId: String?

    public init(jobId: String? = nil, code: String, message: String, recovery: String, requestId: String? = nil) {
        self.jobId = jobId
        self.code = code
        self.message = message
        self.recovery = recovery
        self.requestId = requestId
    }
}

public struct PongEvent: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "pong"

    public init() {}
}
