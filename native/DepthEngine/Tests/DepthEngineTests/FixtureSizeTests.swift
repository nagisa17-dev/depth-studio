// fixture-gen --size WxH 플러밍 단위 테스트 — 파싱 규칙과 withSize가 다른 필드를 보존하는지 확인 (Phase 5 QA)
import DepthEngineTestSupport
import Foundation
import MediaIO

final class FixtureSizeTests: XCTestCase {
    func testParseSizeArgumentAcceptsWidthXHeight() {
        let parsed = FixtureProfile.parseSizeArgument("1920x1080")
        XCTAssertEqual(parsed?.width, 1920)
        XCTAssertEqual(parsed?.height, 1080)
    }

    func testParseSizeArgumentRejectsMalformedInput() {
        XCTAssertNil(FixtureProfile.parseSizeArgument("1920"), "구분자 없는 입력은 nil이어야 함")
        XCTAssertNil(FixtureProfile.parseSizeArgument("abcxdef"), "정수가 아닌 입력은 nil이어야 함")
        XCTAssertNil(FixtureProfile.parseSizeArgument("0x100"), "0 이하 값은 nil이어야 함")
        XCTAssertNil(FixtureProfile.parseSizeArgument("100x0"), "0 이하 값은 nil이어야 함")
        XCTAssertNil(FixtureProfile.parseSizeArgument("1920x1080x60"), "구성요소 2개가 아니면 nil이어야 함")
    }

    func testWithSizeOverridesOnlyWidthAndHeight() {
        guard let base = FixtureProfiles.profile(named: "cfr30") else {
            XCTFail("cfr30 프로파일을 찾을 수 없음")
            return
        }
        let resized = base.withSize(width: 1920, height: 1080)

        XCTAssertEqual(resized.width, 1920)
        XCTAssertEqual(resized.height, 1080)
        XCTAssertEqual(resized.name, base.name)
        XCTAssertEqual(resized.timescale, base.timescale)
        XCTAssertEqual(resized.durationTicks(0), base.durationTicks(0), "duration 규칙은 그대로 보존되어야 함")
    }
}
