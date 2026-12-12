// 처리 작업 설정값 — Electron GUI가 start 커맨드에 담아 전달하는 사용자 파라미터
import Foundation

public struct JobSettings: Codable, Equatable {
    public var fps: Int = 30
    /// 0 = 원본 해상도 유지(리사이즈 없음, 짝수 강제만 적용) sentinel. 그 외 512/768/1024.
    public var maxSide: Int = 768
    public var style: String = "gray"
    public var invert: Bool = false
    public var smoothing: Double = 0.35
    /// 0 = preview 끄기 sentinel. 그 외 2/5.
    public var previewFps: Int = 5
    /// CoreML compute units 선택 — "all"(기본)|"ane"|"gpu"|"cpu". CLI `--compute-units`와 동일 값 집합
    /// (GUI MODEL 패널의 Compute Units 설정을 IPC로 전달하기 위한 확장 필드).
    public var computeUnits: String = "all"

    public init(
        fps: Int = 30,
        maxSide: Int = 768,
        style: String = "gray",
        invert: Bool = false,
        smoothing: Double = 0.35,
        previewFps: Int = 5,
        computeUnits: String = "all"
    ) {
        self.fps = fps
        self.maxSide = maxSide
        self.style = style
        self.invert = invert
        self.smoothing = smoothing
        self.previewFps = previewFps
        self.computeUnits = computeUnits
    }
}
