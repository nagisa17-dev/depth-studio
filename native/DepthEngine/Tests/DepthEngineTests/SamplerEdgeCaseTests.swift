// A14 — Sampler 경계 케이스 단위 테스트 (순수 로직, 비디오 의존성 없음). SamplerLogicTests.swift의
// 일반 케이스를 보완하는 극단 시나리오만 다룬다.
import CoreMedia
import DepthEngineTestSupport
import DepthPipeline
import Foundation

private final class EdgeTestFrame {
    let tag: Int
    init(_ tag: Int) { self.tag = tag }
}

private struct EdgeRecordedEmission {
    let index: Int
    let tag: Int
    let isUnique: Bool
}

private func runEdgeSampler(
    durationSeconds: Double,
    sourcePTS: [CMTime]
) -> (outputCount: Int, emissions: [EdgeRecordedEmission]) {
    let sampler = Sampler<EdgeTestFrame>(durationSeconds: durationSeconds)
    var recorded: [EdgeRecordedEmission] = []
    let collect: (SamplerEmission<EdgeTestFrame>) -> Void = { emission in
        recorded.append(EdgeRecordedEmission(index: emission.index, tag: emission.frame.tag, isUnique: emission.isUnique))
    }
    for (i, pts) in sourcePTS.enumerated() {
        sampler.feed(pts: pts, frame: EdgeTestFrame(i), emit: collect)
    }
    sampler.finish(emit: collect)
    return (sampler.outputCount, recorded)
}

final class SamplerEdgeCaseTests: XCTestCase {
    /// (a) 단일 프레임 소스, N_out>1 — 첫 슬롯만 고유(true)이고 나머지 전부 복제(false)여야 한다.
    func testSingleFrameSourceProducesAllDuplicatesAfterFirst() throws {
        let sourcePTS = [CMTime(value: 0, timescale: 30)]
        let (outputCount, emissions) = runEdgeSampler(durationSeconds: 1.0, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 30)
        XCTAssertEqual(emissions.count, 30)
        XCTAssertTrue(emissions[0].isUnique, "첫 슬롯은 고유 emit이어야 함")
        for k in 1..<30 {
            XCTAssertFalse(emissions[k].isUnique, "k=\(k)는 복제(단일 소스 프레임 재사용)여야 함")
            XCTAssertEqual(emissions[k].tag, 0, "모든 슬롯이 동일한(유일한) 소스 프레임을 참조해야 함")
        }
    }

    /// (b) 첫 소스 PTS가 여러 target보다 뒤(> 여러 target)인 경우 — 앞선 target들은 모두 그 첫 프레임을
    /// 사용해야 한다(prev가 없으므로 cur가 곧바로 선택됨). 첫 프레임 도착 시 target 0/1/2/3이 한꺼번에
    /// emit되며, 그중 k=0만 고유이고 k=1,2,3은 복제다(동일 프레임 재사용).
    func testFirstSourcePTSAheadOfSeveralTargetsUsesFirstFrameForLeadingSlots() throws {
        // 첫 프레임이 target 3(=3/30초)에 도착 — target 0,1,2,3이 모두 이 프레임을 써야 한다.
        let sourcePTS: [CMTime] = [
            CMTime(value: 3, timescale: 30),
            CMTime(value: 4, timescale: 30),
            CMTime(value: 5, timescale: 30)
        ]
        let (outputCount, emissions) = runEdgeSampler(durationSeconds: 5.0 / 30.0, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 5) // round(5/30 * 30) = 5
        XCTAssertEqual(emissions.count, 5)
        // target 0,1,2,3은 모두 첫(tag=0) 프레임을 써야 한다.
        for k in 0...3 {
            XCTAssertEqual(emissions[k].tag, 0, "target k=\(k)는 아직 도착하지 않은 target보다 앞서 도착한 첫 프레임을 써야 함")
        }
        XCTAssertTrue(emissions[0].isUnique, "target 0은 첫 emit이므로 고유")
        XCTAssertFalse(emissions[1].isUnique, "target 1은 동일 프레임 재사용이므로 복제")
        XCTAssertFalse(emissions[2].isUnique, "target 2도 복제")
        XCTAssertFalse(emissions[3].isUnique, "target 3도 복제")
        // target 4(=4/30초)는 두 번째 소스 프레임(tag=1, pts=4/30)과 정확히 일치 → 고유.
        XCTAssertEqual(emissions[4].tag, 1)
        XCTAssertTrue(emissions[4].isUnique)
    }

    /// (c) 10분(600s) 29.97fps(=30000/1001, FixtureProfiles.cfr2997과 동일 패턴) 합성 PTS — 정수 CMTime
    /// 산술만으로 대량(약 18000 target, 약 17982 소스 프레임) 처리해도 드리프트나 크래시 없이 정확한
    /// N_out과 정합적인 고유/복제 집계를 내는지 확인한다(순수 로직 — 비디오 I/O 없이 빠르게 실행됨).
    func testTenMinute2997DriftDoesNotDesyncOutputCount() throws {
        let durationSeconds = 600.0
        // 29.97fps: 프레임 duration = 1001/30000초, PTS는 정수 tick 누적(L-003 규칙 그대로).
        var sourcePTS: [CMTime] = []
        var accumulatedTicks: Int64 = 0
        let targetTicks = Int64((durationSeconds * 30000).rounded())
        while accumulatedTicks < targetTicks {
            sourcePTS.append(CMTime(value: accumulatedTicks, timescale: 30000))
            accumulatedTicks += 1001
        }

        let (outputCount, emissions) = runEdgeSampler(durationSeconds: durationSeconds, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 18000, "N_out = round(600*30) = 18000이어야 함")
        XCTAssertEqual(emissions.count, 18000, "emit 횟수는 정확히 N_out과 같아야 함(드리프트로 인한 과다/과소 emit 없음)")

        // 정렬 불변식: index가 0..<18000을 정확히 한 번씩, 오름차순으로 커버해야 한다.
        for (k, emission) in emissions.enumerated() {
            XCTAssertEqual(emission.index, k, "emit 순서가 target index와 정확히 일치해야 함(k=\(k))")
        }

        let uniqueCount = emissions.filter { $0.isUnique }.count
        // 29.97fps 소스가 30fps 출력보다 살짝 느리므로 대부분의 소스 프레임은 최소 한 번 고유 emit되어야
        // 한다(스킵 없음). 단, 아주 마지막 소스 프레임은 예외가 될 수 있다 — 이번 케이스는 누적 tick이
        // 정확히 600.0s에 딱 맞아떨어지지 않아(1001 tick 단위로는 나누어떨어지지 않음) 마지막 소스 프레임의
        // PTS(599.9994s)가 마지막 target(17999/30=599.9667s)보다 뒤에 와, 그 직전 프레임이 이미 마지막
        // target을 채운 뒤라 마지막 프레임 자체는 어떤 target에도 선택되지 못하고 버려진다(실측 확인 —
        // Sampler의 정상 동작이며 버그 아님: "다음 프레임이 이미 모든 남은 target을 채웠다면 그 이전
        // 프레임은 결코 필요해지지 않는다"). 따라서 "스킵(미사용) 소스 프레임 수"는 최대 1개까지 허용한다.
        let unusedSourceFrames = sourcePTS.count - uniqueCount
        XCTAssertLessThanOrEqual(unusedSourceFrames, 1, "29.97fps<30fps에서는 꼬리의 최대 1프레임 외에는 스킵이 없어야 함(실측 미사용 \(unusedSourceFrames)개)")
        XCTAssertTrue(uniqueCount < outputCount, "고유 프레임 수는 출력 프레임 수보다 적어야 함(일부 복제 필요)")
    }

    /// (d) N_out 반올림 경계 — duration 149.5/30초는 149.5가 정확히 반정수(half) 경계다. Swift `.rounded()`
    /// 기본 규칙(toNearestOrAwayFromZero)에 따라 150으로 반올림되어야 한다(round-half-away-from-zero).
    func testOutputCountRoundHalfBoundary() throws {
        let duration = 149.5 / 30.0
        XCTAssertEqual(Sampler<EdgeTestFrame>(durationSeconds: duration).outputCount, 150)
    }
}
