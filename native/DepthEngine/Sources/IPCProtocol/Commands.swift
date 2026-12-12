// GUI → 엔진 커맨드 메시지 타입 (probe/start/cancel/shutdown/ping)
import Foundation

public struct ProbeCommand: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "probe"
    public var inputPath: String
    /// GUI가 붙인 상관관계 id — 프로토콜에 job id가 없는 probe 응답(metadata/error)을 정확히 짝지으려면
    /// "다음에 오는 이벤트"로 근사하는 대신 이 값을 그대로 되돌려 받아 비교해야 한다 (F9).
    public var requestId: String?

    public init(inputPath: String, requestId: String? = nil) {
        self.inputPath = inputPath
        self.requestId = requestId
    }
}

public struct StartCommand: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "start"
    public var jobId: String
    public var inputPath: String
    public var outputPath: String
    public var settings: JobSettings

    public init(jobId: String, inputPath: String, outputPath: String, settings: JobSettings) {
        self.jobId = jobId
        self.inputPath = inputPath
        self.outputPath = outputPath
        self.settings = settings
    }
}

public struct CancelCommand: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "cancel"
    public var jobId: String

    public init(jobId: String) {
        self.jobId = jobId
    }
}

public struct ShutdownCommand: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "shutdown"

    public init() {}
}

public struct PingCommand: Codable, Equatable {
    public var version: Int = 1
    public var type: String = "ping"

    public init() {}
}
