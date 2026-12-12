// A6 — OutputValidator 전용 단위 테스트: frameCount==1 자명한 CFR + expectedFrameCount 외부 주입
// (자기참조 체크 제거 확인). edit-list 매핑 자체(firstPTSExactZero)는 FixtureValidationIntegrationTests/
// PipelineIntegrationTests가 이미 전 fixture에서 간접 검증한다(L-008 참고).
import DepthEngineTestSupport
import Foundation
import MediaIO

final class OutputValidatorTests: XCTestCase {
    private func tempURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-validator-\(name)-\(UUID().uuidString).mp4")
    }

    /// 1프레임 출력 — 델타(간격)가 존재하지 않으므로 자명하게 CFR로 판정되어야 한다(리뷰 A6: 이전 버전은
    /// `frameCount>1 && ...`이 항상 false가 되어 정상적인 1프레임 출력조차 "CFR 아님"으로 오판했다).
    func testSingleFrameOutputIsTriviallyCFR() async throws {
        let url = tempURL("single-frame")
        defer { try? FileManager.default.removeItem(at: url) }

        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        // durationSeconds를 아주 작게 주면 frameCount(forDurationSeconds:)의 max(count,1) 폴백으로 정확히
        // 1프레임만 기록된다(targetTicks가 round(0.01*30)=0이 되어 while 루프가 즉시 종료).
        let frameCount = try FixtureWriter().write(profile: profile, durationSeconds: 0.01, to: url)
        XCTAssertEqual(frameCount, 1, "이 테스트의 전제(1프레임 픽스처) 확인")

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30, expectedFrameCount: 1)
        XCTAssertEqual(report.frameCount, 1)
        XCTAssertTrue(report.isCFR, "1프레임 출력은 델타 위반 대상이 없으므로 자명하게 CFR이어야 함")
        XCTAssertTrue(report.monotonicAfterSort, "1프레임은 정렬 위반이 있을 수 없음")
    }

    /// expectedFrameCount를 명시적으로 틀리게 주면 반드시 실패해야 한다 — 이 파라미터가 실제로 쓰이고
    /// 있음을 증명한다(자기참조였다면 외부 값과 무관하게 항상 통과했을 것).
    func testExplicitWrongExpectedFrameCountFailsEvenForWellFormedFile() async throws {
        let url = tempURL("wrong-expected")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1.0, to: url) // 실제 30프레임

        let reportWithWrongExpectation = try await OutputValidator().validateCFR(url: url, expectedFps: 30, expectedFrameCount: 999)
        XCTAssertFalse(reportWithWrongExpectation.expectedFrameCountOK, "명시적으로 틀린 기대값(999)은 실패해야 함(자기참조라면 무시되고 통과했을 것)")

        let reportWithCorrectExpectation = try await OutputValidator().validateCFR(url: url, expectedFps: 30, expectedFrameCount: 30)
        XCTAssertTrue(reportWithCorrectExpectation.expectedFrameCountOK, "올바른 명시적 기대값(30)은 통과해야 함")
    }

    /// expectedFrameCount를 생략(nil)하면 이 파일 자신의 probe duration으로 폴백한다(단독 CLI 점검용 —
    /// output-verify에서 소스 정보 없이 쓰는 경로).
    func testNilExpectedFrameCountFallsBackToSelfProbedDuration() async throws {
        let url = tempURL("nil-expected")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1.0, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30, expectedFrameCount: nil)
        XCTAssertTrue(report.expectedFrameCountOK, "폴백(자기 duration 기준)은 정상 파일에서 통과해야 함")
        XCTAssertEqual(report.expectedFrameCount, 30, "폴백 기대값은 파일 자신의 duration*fps 반올림이어야 함")
    }

    /// firstPTSExactZero 필드가 정상 파일(edit-list 보정 후 presentation 시작이 정확히 0)에서 true인지 확인
    /// (L-008 — media PTS는 +2/30s 밀려 있어도 presentation은 0에서 시작해야 함).
    func testFirstPTSExactZeroForWellFormedFile() async throws {
        let url = tempURL("first-pts-zero")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1.0, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30)
        XCTAssertTrue(report.firstPTSExactZero, "정상 CFR 출력은 edit-list 보정 후 presentation PTS가 정확히 0에서 시작해야 함")
        XCTAssertEqual(report.firstPTSSeconds, 0.0, accuracy: 0.0001)
    }

    /// F15: PTS 무결성과 별개로 AVFoundation 자체의 재생 가능 판정(isPlayable)도 정상 파일에서는 true여야
    /// 한다 — PTS 분석만으로는 못 잡는 컨테이너 구조 손상(예: 손상된 moov)을 보강하는 별개 불변식이다.
    func testWellFormedFileIsPlayable() async throws {
        let url = tempURL("playable")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "cfr30"))
        _ = try FixtureWriter().write(profile: profile, durationSeconds: 1.0, to: url)

        let report = try await OutputValidator().validateCFR(url: url, expectedFps: 30)
        XCTAssertTrue(report.isPlayable, "정상적으로 쓰여진 CFR mp4는 AVFoundation이 재생 가능하다고 판정해야 함")
    }
}
