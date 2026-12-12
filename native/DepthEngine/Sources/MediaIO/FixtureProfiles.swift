// 이름 있는 픽스처 프로파일 카탈로그 — cfr24/25/2997/30/60·vfr·portrait·scenecut
import Foundation
import CoreGraphics

public enum FixtureProfiles {
    public static let allNames = [
        "cfr24", "cfr25", "cfr2997", "cfr30", "cfr60", "vfr", "portrait", "scenecut",
        "markers0", "markers90", "markers180", "markers270"
    ]

    private static let defaultWidth = 640
    private static let defaultHeight = 360

    public static func profile(named name: String) -> FixtureProfile? {
        switch name {
        case "cfr24": return cfr(name: "cfr24", fps: 24)
        case "cfr25": return cfr(name: "cfr25", fps: 25)
        case "cfr2997": return cfr2997()
        case "cfr30": return cfr(name: "cfr30", fps: 30)
        case "cfr60": return cfr(name: "cfr60", fps: 60)
        case "vfr": return vfr()
        case "portrait": return portrait()
        case "scenecut": return scenecut()
        case "markers0": return markers(name: "markers0", degrees: 0)
        case "markers90": return markers(name: "markers90", degrees: 90)
        case "markers180": return markers(name: "markers180", degrees: 180)
        case "markers270": return markers(name: "markers270", degrees: 270)
        default: return nil
        }
    }

    /// 정수 CFR: PTS = i / fps
    private static func cfr(name: String, fps: Int32) -> FixtureProfile {
        FixtureProfile(name: name, width: defaultWidth, height: defaultHeight, timescale: fps) { _ in 1 }
    }

    /// 29.97fps: PTS = i * 1001 / 30000
    private static func cfr2997() -> FixtureProfile {
        FixtureProfile(name: "cfr2997", width: defaultWidth, height: defaultHeight, timescale: 30000) { _ in 1001 }
    }

    /// VFR: timescale 600 기준 [20, 40, 10, 30] tick 반복 (33ms/67ms/17ms/50ms 패턴)
    private static func vfr() -> FixtureProfile {
        let cycle: [Int64] = [20, 40, 10, 30]
        return FixtureProfile(name: "vfr", width: defaultWidth, height: defaultHeight, timescale: 600) { i in
            cycle[i % cycle.count]
        }
    }

    /// cfr30과 동일한 타이밍이지만 원본 크기(640×360)에 90도 회전 transform을 적용 — 세로 촬영 시뮬레이션
    private static func portrait() -> FixtureProfile {
        FixtureProfile(
            name: "portrait",
            width: defaultWidth,
            height: defaultHeight,
            timescale: 30,
            transform: CGAffineTransform(rotationAngle: .pi / 2)
        ) { _ in 1 }
    }

    /// cfr30과 동일한 타이밍이지만 2초마다 콘텐츠 패턴이 하드컷된다 (장면전환 감지 테스트용)
    private static func scenecut() -> FixtureProfile {
        FixtureProfile(
            name: "scenecut",
            width: defaultWidth,
            height: defaultHeight,
            timescale: 30,
            sceneCutEverySeconds: 2.0
        ) { _ in 1 }
    }

    /// A16: 640×360 비대칭 코너 마커 콘텐츠, `degrees`만큼 회전된 preferredTransform(AVAssetWriterInput.transform).
    /// CFR 30fps — 회전/미러링/업라이트 콘텐츠 정확성 검증용(portrait 프로파일은 세로 여부만 검증했고
    /// 코너 대응까지는 증명하지 못했다).
    private static func markers(name: String, degrees: Int) -> FixtureProfile {
        let radians = Double(degrees) * .pi / 180.0
        return FixtureProfile(
            name: name,
            width: defaultWidth,
            height: defaultHeight,
            timescale: 30,
            transform: CGAffineTransform(rotationAngle: radians),
            usesCornerMarkers: true
        ) { _ in 1 }
    }
}
