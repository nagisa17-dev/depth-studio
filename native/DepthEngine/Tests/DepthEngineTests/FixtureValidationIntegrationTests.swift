// 픽스처 생성 + 검증 통합 테스트 — cfr30/vfr/cfr2997 1초 픽스처로 CFR 판정 회로 전체를 확인한다
import DepthEngineTestSupport
import Foundation
import MediaIO

final class FixtureValidationIntegrationTests: XCTestCase {
    private func tempURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-fixture-\(name)-\(UUID().uuidString).mp4")
    }

    func testCFR30FixturePassesValidation() async throws {
        let url = tempURL("cfr30")
        defer { try? FileManager.default.removeItem(at: url) }

        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30)

        XCTAssertTrue(report.isCFR, "cfr30 픽스처는 30fps CFR로 판정되어야 함")
        XCTAssertTrue(report.monotonicAfterSort)
        XCTAssertTrue(report.expectedFrameCountOK)
        XCTAssertLessThanOrEqual(abs(report.frameCount - 30), 1)
    }

    func testVFRFixtureIsNotCFR30() async throws {
        let url = tempURL("vfr")
        defer { try? FileManager.default.removeItem(at: url) }

        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "vfr"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30)

        XCTAssertFalse(report.isCFR, "vfr 픽스처는 30fps 기준 CFR이 아니어야 함")
    }

    func testCFR2997FixtureIsNotCFR30ButFrameCountIsClose() async throws {
        let url = tempURL("cfr2997")
        defer { try? FileManager.default.removeItem(at: url) }

        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr2997"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30)

        XCTAssertFalse(report.isCFR, "cfr2997 픽스처는 30fps 기준 CFR이 아니어야 함")
        XCTAssertLessThanOrEqual(abs(report.frameCount - 30), 1)
    }
}
