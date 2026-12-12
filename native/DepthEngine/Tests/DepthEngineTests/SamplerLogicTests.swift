// Sampler 순수 로직 단위 테스트 — 비디오 없이 합성 PTS 시퀀스만으로 검증 (architecture.md §3)
import CoreMedia
import DepthEngineTestSupport
import DepthPipeline
import Foundation
import MediaIO

/// 테스트 전용 불투명 프레임 참조 — 참조 동일성(===)만 의미가 있다. 정수 태그는 디버깅 편의용.
private final class TestFrame {
    let tag: Int
    init(_ tag: Int) { self.tag = tag }
}

private struct RecordedEmission {
    let index: Int
    let tag: Int
    let isUnique: Bool
}

/// 소스 프레임 (pts, tag) 시퀀스를 Sampler에 흘려보내고 emit 기록을 모은다.
private func runSampler(
    durationSeconds: Double,
    sourcePTS: [CMTime]
) -> (outputCount: Int, emissions: [RecordedEmission]) {
    let sampler = Sampler<TestFrame>(durationSeconds: durationSeconds)
    var recorded: [RecordedEmission] = []
    let collect: (SamplerEmission<TestFrame>) -> Void = { emission in
        recorded.append(RecordedEmission(index: emission.index, tag: emission.frame.tag, isUnique: emission.isUnique))
    }

    for (i, pts) in sourcePTS.enumerated() {
        sampler.feed(pts: pts, frame: TestFrame(i), emit: collect)
    }
    sampler.finish(emit: collect)
    return (sampler.outputCount, recorded)
}

/// `|a - b|`를 CMTime 유리수 산술로 정확히 계산한다(Double/초 변환은 서로 다른 timescale 프레임이
/// target과 정확히 동일 거리일 때 반올림으로 동률 판정을 흔들 수 있다 — Sampler.swift와 동일 이유).
private func exactDistance(_ a: CMTime, _ b: CMTime) -> CMTime {
    let diff = CMTimeSubtract(a, b)
    return CMTimeCompare(diff, .zero) < 0 ? CMTimeSubtract(.zero, diff) : diff
}

/// 브루트포스 참조 구현 — target마다 전체 소스 PTS를 선형 스캔해 최근접(동률은 이전 인덱스 우선)을 고른다.
/// Sampler의 스트리밍 1-frame-lookahead 알고리즘과 독립적으로 구현해 교차검증한다.
private func bruteForceNearestIndices(sourcePTS: [CMTime], outputCount: Int) -> [Int] {
    var result: [Int] = []
    for k in 0..<outputCount {
        let target = CMTime(value: Int64(k), timescale: 30)
        var bestIndex = 0
        var bestDistance = CMTime.positiveInfinity
        for (i, pts) in sourcePTS.enumerated() {
            let distance = exactDistance(pts, target)
            // 순방향(오름차순 i) 스캔이므로 "엄격히 더 가까울 때만 갱신"하면 동률 시 더 이른 인덱스가
            // 자연히 유지된다 — Sampler의 "prev 우선(<=)" 규칙과 동치. CMTimeCompare는 서로 다른
            // timescale도 정확한 유리수 비교로 처리하므로 부동소수 반올림에 의한 오판이 없다.
            if CMTimeCompare(distance, bestDistance) < 0 {
                bestDistance = distance
                bestIndex = i
            }
        }
        result.append(bestIndex)
    }
    return result
}

final class SamplerLogicTests: XCTestCase {
    /// (a) 24fps 5s → N_out 150, unique 120, duplicate 30, 전 target이 브루트포스 최근접과 일치.
    func testCFR24FiveSeconds() throws {
        let sourceCount = 120 // 24fps * 5s
        let sourcePTS = (0..<sourceCount).map { CMTime(value: Int64($0), timescale: 24) }

        let (outputCount, emissions) = runSampler(durationSeconds: 5.0, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 150)
        XCTAssertEqual(emissions.count, 150)

        let uniqueCount = emissions.filter { $0.isUnique }.count
        let duplicateCount = emissions.filter { !$0.isUnique }.count
        XCTAssertEqual(uniqueCount, 120)
        XCTAssertEqual(duplicateCount, 30)

        let reference = bruteForceNearestIndices(sourcePTS: sourcePTS, outputCount: outputCount)
        for k in 0..<outputCount {
            XCTAssertEqual(emissions[k].tag, reference[k], "target k=\(k)에서 브루트포스 최근접과 불일치")
        }
    }

    /// (b) 60fps 2s → N_out 60, unique 60(연속 중복 없음), 소스 중 60개는 한 번도 선택되지 않음(스킵).
    func testCFR60TwoSeconds() throws {
        let sourceCount = 120 // 60fps * 2s
        let sourcePTS = (0..<sourceCount).map { CMTime(value: Int64($0), timescale: 60) }

        let (outputCount, emissions) = runSampler(durationSeconds: 2.0, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 60)
        XCTAssertEqual(emissions.count, 60)

        let uniqueCount = emissions.filter { $0.isUnique }.count
        XCTAssertEqual(uniqueCount, 60, "60fps 소스는 인접 target끼리 서로 다른 프레임을 골라야 함(복제 없음)")

        let chosenTags = Set(emissions.map { $0.tag })
        let skippedCount = sourceCount - chosenTags.count
        XCTAssertEqual(skippedCount, 60, "60fps 소스 절반은 어떤 target에도 선택되지 않아야 함(스킵, 추론 안 함)")

        let reference = bruteForceNearestIndices(sourcePTS: sourcePTS, outputCount: outputCount)
        for k in 0..<outputCount {
            XCTAssertEqual(emissions[k].tag, reference[k], "target k=\(k)에서 브루트포스 최근접과 불일치")
        }
    }

    /// (c) VFR 패턴(FixtureProfiles의 vfr 사이클: 20/40/10/30 tick @ timescale 600) → 전 target이
    /// 브루트포스 최근접 참조와 일치하는지 검증.
    func testVFRPatternMatchesBruteForce() throws {
        // FixtureProfiles.vfr()와 동일한 사이클(반복 생성 로직 재사용 — MediaIO의 실제 픽스처 정의를 그대로 따름).
        let profile = try XCTUnwrap(FixtureProfiles.profile(named: "vfr"))
        let durationSeconds = 5.0

        var sourcePTS: [CMTime] = []
        var accumulatedTicks: Int64 = 0
        var frameIndex = 0
        let targetTicks = Int64((durationSeconds * Double(profile.timescale)).rounded())
        while accumulatedTicks < targetTicks {
            sourcePTS.append(CMTime(value: accumulatedTicks, timescale: profile.timescale))
            accumulatedTicks += profile.durationTicks(frameIndex)
            frameIndex += 1
        }

        let (outputCount, emissions) = runSampler(durationSeconds: durationSeconds, sourcePTS: sourcePTS)
        XCTAssertEqual(outputCount, 150)
        XCTAssertEqual(emissions.count, 150)

        let reference = bruteForceNearestIndices(sourcePTS: sourcePTS, outputCount: outputCount)
        for k in 0..<outputCount {
            XCTAssertEqual(emissions[k].tag, reference[k], "VFR target k=\(k)에서 브루트포스 최근접과 불일치")
        }
    }

    /// (d) rebase 불변성: 1.0s에서 시작하는 소스 PTS를 첫 샘플 기준으로 rebase하면, 0s에서 시작하는
    /// 동일 간격 시퀀스와 emit 패턴(선택된 프레임 순번 + isUnique)이 완전히 동일해야 한다.
    func testRebaseInvarianceToAbsoluteStartOffset() throws {
        let sourceCount = 120 // 24fps * 5s
        let baselinePTS = (0..<sourceCount).map { CMTime(value: Int64($0), timescale: 24) }
        let (_, baselineEmissions) = runSampler(durationSeconds: 5.0, sourcePTS: baselinePTS)

        // 1.0s 오프셋에서 시작하는 소스 — FrameReader가 하는 것과 동일하게 "첫 샘플 PTS"를 빼 rebase한다.
        let offsetSeconds = CMTime(seconds: 1.0, preferredTimescale: 24)
        let shiftedRaw = baselinePTS.map { CMTimeAdd($0, offsetSeconds) }
        let basePTS = shiftedRaw[0]
        let rebasedPTS = shiftedRaw.map { CMTimeSubtract($0, basePTS) }

        let (_, rebasedEmissions) = runSampler(durationSeconds: 5.0, sourcePTS: rebasedPTS)

        XCTAssertEqual(rebasedEmissions.count, baselineEmissions.count)
        for k in 0..<baselineEmissions.count {
            XCTAssertEqual(rebasedEmissions[k].tag, baselineEmissions[k].tag, "rebase 후 k=\(k) 선택 프레임 불일치")
            XCTAssertEqual(rebasedEmissions[k].isUnique, baselineEmissions[k].isUnique, "rebase 후 k=\(k) isUnique 불일치")
        }
    }

    /// (e) tail: 소스가 4.9s(=147/30)에서 끝나고 duration은 5.0s → 마지막 프레임(index 147)이 남은
    /// 슬롯(148, 149)에 복제되어 N_out=150을 채운다.
    func testTailFillDuplicatesLastFrameWhenSourceEndsEarly() throws {
        // 148개 프레임, pts = i/30 (i=0..147) → 마지막 pts = 147/30 = 4.9s 정확히.
        let sourceCount = 148
        let sourcePTS = (0..<sourceCount).map { CMTime(value: Int64($0), timescale: 30) }

        let (outputCount, emissions) = runSampler(durationSeconds: 5.0, sourcePTS: sourcePTS)

        XCTAssertEqual(outputCount, 150)
        XCTAssertEqual(emissions.count, 150)

        // k=0..147은 각자 자신과 동일 인덱스의 소스 프레임과 정확히 일치(거리 0)해야 한다.
        for k in 0...147 {
            XCTAssertEqual(emissions[k].tag, k, "k=\(k)는 동일 인덱스 소스 프레임과 정확히 일치해야 함")
        }
        // k=148, 149는 마지막 소스 프레임(147)의 복제여야 하고, isUnique=false여야 한다(추론 생략).
        XCTAssertEqual(emissions[148].tag, 147)
        XCTAssertFalse(emissions[148].isUnique, "tail 복제 프레임은 isUnique=false여야 함")
        XCTAssertEqual(emissions[149].tag, 147)
        XCTAssertFalse(emissions[149].isUnique, "tail 복제 프레임은 isUnique=false여야 함")

        let uniqueCount = emissions.filter { $0.isUnique }.count
        XCTAssertEqual(uniqueCount, 148, "소스 프레임 148개가 모두 최소 한 번씩은 고유 emit이어야 함")
    }

    /// (f) N_out 최솟값 1 — duration이 0이거나 30fps 기준 반올림 시 0이 되는 극단적으로 짧은 값이어도
    /// 최소 1은 보장되어야 한다.
    func testOutputCountMinimumIsOne() throws {
        XCTAssertEqual(Sampler<TestFrame>(durationSeconds: 0.0).outputCount, 1)
        // 1/90초는 30fps 기준 round(1/90 * 30) = round(0.333) = 0 → max(1, 0) = 1로 클램프되어야 함.
        XCTAssertEqual(Sampler<TestFrame>(durationSeconds: 1.0 / 90.0).outputCount, 1)
    }
}
