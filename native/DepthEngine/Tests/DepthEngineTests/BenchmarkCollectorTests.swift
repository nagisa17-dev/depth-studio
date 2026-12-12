// A10 — 5초 rolling fps 경계(half-open window) 단위 테스트. 순수 함수(timestamps 배열)만으로 검증하며
// 비디오/모델 의존성이 없다. 이전 버전은 closed window([now-5, now])라 정확히 30.0fps로 균일한 스트림에서도
// 5초 창에 151개 이벤트가 잡혀 30.2fps로 과대 산출하는 경계 버그가 있었다(리뷰 A10).
import DepthEngineTestSupport
import DepthPipeline
import Foundation

final class BenchmarkCollectorTests: XCTestCase {
    /// 인덱스마다 독립적으로 `k/fps`를 계산한다 — `t += interval`처럼 Double을 반복 누적하면 오차가
    /// 누적(drift)되어 경계값 근처 판정이 흔들린다(L-003과 동일한 함정: "Double 누적 금지"). 각 값을
    /// 정수 k로부터 한 번의 나눗셈으로만 구하면 반올림 오차가 누적되지 않는다.
    private func syntheticTimestamps(fps: Double, durationSeconds: Double) -> [Double] {
        let count = Int((durationSeconds * fps).rounded(.down)) + 1
        return (0..<count).map { Double($0) / fps }
    }

    /// 정확히 30.0fps로 균일한 스트림 — half-open 윈도우 보정 후 rollingFpsMin이 정확히 30.0이어야 한다
    /// (구 버전은 30.2를 냈다 — 이 값 자체가 회귀 검출 지점).
    func testRollingFpsMinExactlyThirtyAtExactBoundary() throws {
        let timestamps = syntheticTimestamps(fps: 30.0, durationSeconds: 10.0)
        let result = BenchmarkCollector.rollingFpsMin(timestamps: timestamps, windowSeconds: 5.0)
        XCTAssertEqual(result, 30.0, accuracy: 0.0001, "정확히 30.0fps 스트림은 half-open 윈도우에서 정확히 30.0이어야 함(실측 \(result))")
    }

    /// 29.9fps 균일 스트림 — 수학적으로 29.9×5.0=149.5(정확히 반정수)이라 half-open 경계가 이 동률을
    /// "위로"(150개, 30.0fps) 해소한다는 사실을 실측·수식 양쪽으로 확인했다(반정수 tie는 fps나 duration을
    /// 바꿔도 사라지지 않는 29.9×5.0 고유의 성질 — 부동소수 오차가 아니라 정확한 유리수 관계다). 즉
    /// "완벽하게 균일한" 29.9fps 합성 스트림은 이 5초 창 정의 하에서 정확히 30.0을 낸다 — 이 값 자체가
    /// 회귀 검출 지점(이 계산이 바뀌면 실패해야 함)이며, "30 미만이어야 한다"는 순진한 기대는 틀렸다는
    /// 것을 이 테스트가 명시적으로 기록한다.
    func testRollingFpsMinAt29Point9UniformHitsExactTieAtThirty() throws {
        let timestamps = syntheticTimestamps(fps: 29.9, durationSeconds: 10.0)
        let result = BenchmarkCollector.rollingFpsMin(timestamps: timestamps, windowSeconds: 5.0)
        XCTAssertEqual(result, 30.0, accuracy: 0.0001, "29.9×5.0=149.5 반정수 동률은 half-open 정의상 150개(30.0fps)로 해소되어야 함(실측 \(result))")
    }

    /// 실제로 30 미만임이 명확한(반정수 동률이 없는) 29.8fps — 29.8×5.0=149.0(정수)라 애매함 없이
    /// 매 창마다 정확히 149개, 즉 29.8fps로 나와야 한다(게이트 실패를 정확히 감지하는 대표 케이스).
    func testRollingFpsMinBelowThirtyForUnambiguouslySlowerStream() throws {
        let timestamps = syntheticTimestamps(fps: 29.8, durationSeconds: 10.0)
        let result = BenchmarkCollector.rollingFpsMin(timestamps: timestamps, windowSeconds: 5.0)
        XCTAssertEqual(result, 29.8, accuracy: 0.0001, "29.8fps(29.8×5=149, 정수라 동률 없음) 스트림은 정확히 29.8이어야 함(실측 \(result))")
        XCTAssertTrue(result < 30.0, "30 미만이어야 게이트 실패를 감지할 수 있음")
    }

    /// 30.1fps 균일 스트림 — 30.1×5.0=150.5(정확히 반정수, 29.9와 대칭적인 동률)이라 half-open 경계가
    /// 151개(30.2fps)로 해소된다. 어느 쪽이든 게이트 기준 30 이상이므로 "게이트 통과"라는 실질적 결론은
    /// 맞지만, 여기서는 29.9 테스트와 대칭을 이루는 정확한 유도값(30.2)까지 검증한다.
    func testRollingFpsMinAt30Point1UniformHitsExactTieAboveThirty() throws {
        let timestamps = syntheticTimestamps(fps: 30.1, durationSeconds: 10.0)
        let result = BenchmarkCollector.rollingFpsMin(timestamps: timestamps, windowSeconds: 5.0)
        XCTAssertEqual(result, 30.2, accuracy: 0.0001, "30.1×5.0=150.5 반정수 동률은 151개(30.2fps)로 해소되어야 함(실측 \(result))")
        XCTAssertTrue(result >= 30.0, "게이트 기준(30 미만이면 실패) 통과 방향이어야 함")
    }

    /// 경계 이벤트 자체(t == now-5)가 윈도우에서 제외되는지 직접 확인 — half-open 정의의 핵심.
    func testEventExactlyAtWindowLowerBoundaryIsExcluded() throws {
        // t=0과 t=5.0 두 이벤트만 있는 스트림. now=5.0일 때 윈도우는 (0.0, 5.0] — t=0은 제외, t=5.0만 포함.
        let timestamps: [Double] = [0.0, 5.0]
        // sawFullWindow 판정(now-first>=5)은 5.0-0.0=5.0>=5.0으로 충족된다.
        let result = BenchmarkCollector.rollingFpsMin(timestamps: timestamps, windowSeconds: 5.0)
        // count=1(경계값 t=0 제외) → fps = 1/5 = 0.2.
        XCTAssertEqual(result, 0.2, accuracy: 0.0001, "half-open 하한 경계(t==now-5)는 윈도우에서 제외되어야 함(실측 \(result))")
    }
}
