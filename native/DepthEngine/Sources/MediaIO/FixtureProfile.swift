// 픽스처 프로파일 정의 — 프레임 duration을 정수 tick 생성 클로저로 표현 (L-003: Double 누적 금지)
import Foundation
import CoreGraphics

public struct FixtureProfile {
    public let name: String
    public let width: Int
    public let height: Int
    /// 모든 프레임 duration/PTS 산술의 기준 timescale (고정)
    public let timescale: Int32
    public let transform: CGAffineTransform
    /// nil이면 장면전환 없음. 값이 있으면 해당 초 간격마다 콘텐츠 패턴이 하드컷된다.
    public let sceneCutEverySeconds: Double?
    /// true면 기존 대각선 그라디언트 대신 4개 비대칭 코너 마커를 그린다(회전 콘텐츠 정확성 검증용, 리뷰 A16).
    public let usesCornerMarkers: Bool
    /// 프레임 인덱스 i의 duration을 `timescale` 기준 정수 tick으로 반환하는 규칙 클로저.
    public let durationTicks: (Int) -> Int64

    public init(
        name: String,
        width: Int,
        height: Int,
        timescale: Int32,
        transform: CGAffineTransform = .identity,
        sceneCutEverySeconds: Double? = nil,
        usesCornerMarkers: Bool = false,
        durationTicks: @escaping (Int) -> Int64
    ) {
        self.name = name
        self.width = width
        self.height = height
        self.timescale = timescale
        self.transform = transform
        self.sceneCutEverySeconds = sceneCutEverySeconds
        self.usesCornerMarkers = usesCornerMarkers
        self.durationTicks = durationTicks
    }

    /// 요청한 길이(초)를 커버하는 데 필요한 총 프레임 수. 사이징 전용 계산이며,
    /// 실제 PTS는 여전히 durationTicks의 정수 누적으로 산출한다 (L-003).
    public func frameCount(forDurationSeconds durationSeconds: Double) -> Int {
        let targetTicks = Int64((durationSeconds * Double(timescale)).rounded())
        var accumulated: Int64 = 0
        var count = 0
        while accumulated < targetTicks {
            accumulated += durationTicks(count)
            count += 1
        }
        return max(count, 1)
    }

    /// 장면전환 등 초 단위 계산에 쓰는 명목 fps. CFR 계열 프로파일에서만 정확하다.
    public var nominalFps: Double {
        Double(timescale) / Double(max(durationTicks(0), 1))
    }

    /// width/height만 덮어쓴 사본을 반환한다(그 외 필드는 그대로 보존) — fixture-gen `--size` 플래그용.
    public func withSize(width: Int, height: Int) -> FixtureProfile {
        FixtureProfile(
            name: name,
            width: width,
            height: height,
            timescale: timescale,
            transform: transform,
            sceneCutEverySeconds: sceneCutEverySeconds,
            usesCornerMarkers: usesCornerMarkers,
            durationTicks: durationTicks
        )
    }

    /// `--size WxH` 형식(예: "1920x1080") 파싱 — 두 양의 정수를 소문자 "x" 구분자로 연결한 형식만 허용한다.
    /// 형식이 맞지 않거나 값이 1 미만이면 nil.
    public static func parseSizeArgument(_ raw: String) -> (width: Int, height: Int)? {
        let parts = raw.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let width = Int(parts[0]), let height = Int(parts[1]),
              width > 0, height > 0
        else {
            return nil
        }
        return (width, height)
    }
}
