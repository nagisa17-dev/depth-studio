// 벤치마크 지표 수집 — 단계별 누적시간·고유추론 지연 분포·5초 rolling fps·RTF·peak RSS (architecture.md §8)
import Foundation

/// `--bench-json`으로 기록되는 전체 벤치 리포트.
public struct BenchmarkReport: Codable, Equatable {
    public let stageTotalsMs: [String: Double]
    public let uniqueInferenceAvgMs: Double
    public let uniqueInferenceMedianMs: Double
    public let uniqueInferenceP95Ms: Double
    public let rollingFpsMin5s: Double
    /// 전체 처리 실시간(wall clock) ÷ 소스 길이(초). **낮을수록 좋음** — 1.0 이하면 실시간보다 빠르다
    /// (게이트: 60초 fixture RTF ≤ 1.0).
    public let realTimeFactor: Double
    public let peakRSSMB: Double
    /// pool에서 새 버퍼를 실제로 획득한 횟수 총합 (리뷰 A12: poolAllocationCount에서 개명).
    public let poolAcquisitionCount: Int
    /// 세 pool(전처리/후처리/인코더)이 본 서로 다른 버퍼 주소 수의 합(각 최대 64개 cap) — 진행 중
    /// pool의 실질 순환 크기 근사치, "high-water live-buffer count" 대체 지표 (리뷰 A12).
    public let distinctBuffersSeen: Int
    /// scene-cut으로 판정되어 시간적 상태(EMA)가 리셋된 횟수 (리뷰 C3 진단 카운터).
    public let sceneCutResetCount: Int
    public let computeUnits: String
    public let uniqueFrameCount: Int
    public let outputFrameCount: Int
    public let totalWallSeconds: Double
    public let sourceDurationSeconds: Double

    /// Swift는 public 구조체라도 명시적 init 없이는 memberwise init을 internal로만 합성한다 — 테스트가
    /// 다른 모듈에서 합성 리포트를 직접 구성할 수 있도록 명시적 public init을 둔다.
    public init(
        stageTotalsMs: [String: Double],
        uniqueInferenceAvgMs: Double,
        uniqueInferenceMedianMs: Double,
        uniqueInferenceP95Ms: Double,
        rollingFpsMin5s: Double,
        realTimeFactor: Double,
        peakRSSMB: Double,
        poolAcquisitionCount: Int,
        distinctBuffersSeen: Int,
        sceneCutResetCount: Int,
        computeUnits: String,
        uniqueFrameCount: Int,
        outputFrameCount: Int,
        totalWallSeconds: Double,
        sourceDurationSeconds: Double
    ) {
        self.stageTotalsMs = stageTotalsMs
        self.uniqueInferenceAvgMs = uniqueInferenceAvgMs
        self.uniqueInferenceMedianMs = uniqueInferenceMedianMs
        self.uniqueInferenceP95Ms = uniqueInferenceP95Ms
        self.rollingFpsMin5s = rollingFpsMin5s
        self.realTimeFactor = realTimeFactor
        self.peakRSSMB = peakRSSMB
        self.poolAcquisitionCount = poolAcquisitionCount
        self.distinctBuffersSeen = distinctBuffersSeen
        self.sceneCutResetCount = sceneCutResetCount
        self.computeUnits = computeUnits
        self.uniqueFrameCount = uniqueFrameCount
        self.outputFrameCount = outputFrameCount
        self.totalWallSeconds = totalWallSeconds
        self.sourceDurationSeconds = sourceDurationSeconds
    }
}

public final class BenchmarkCollector {
    private var stageTotalsMsAccumulator: [String: Double] = [:]
    private var uniqueInferenceLatenciesMs: [Double] = []
    private var uniqueInferenceTimestampsSeconds: [Double] = []
    private let clockStart = DispatchTime.now()

    public init() {}

    public func recordStage(_ name: String, milliseconds: Double) {
        stageTotalsMsAccumulator[name, default: 0] += milliseconds
    }

    /// 고유(추론된) 프레임 1개 완료 시각을 기록한다 — warm-up 호출은 이 경로를 타지 않으므로
    /// 자동으로 "warm-up 제외 평균"이 된다 (architecture.md §8).
    public func recordUniqueInference(milliseconds: Double) {
        uniqueInferenceLatenciesMs.append(milliseconds)
        uniqueInferenceTimestampsSeconds.append(elapsedSeconds())
    }

    public func elapsedSeconds() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - clockStart.uptimeNanoseconds) / 1_000_000_000
    }

    /// 지금까지 기록된 고유추론 이벤트 기준 "현재" 5초 rolling fps — IPC/progress 이벤트의 실시간
    /// inferenceFps 표시용(B5). 게이트 판정용 `rollingFpsMin(timestamps:windowSeconds:)`와 달리 전체
    /// 이력의 최솟값이 아니라 가장 최근 윈도우 값이며, 아직 windowSeconds만큼 데이터가 쌓이지 않은
    /// 초반에는 실제 관측 구간 길이로 나눠 과소평가를 피한다.
    public func currentRollingFps(windowSeconds: Double = 5.0) -> Double {
        guard let now = uniqueInferenceTimestampsSeconds.last, let first = uniqueInferenceTimestampsSeconds.first else {
            return 0
        }
        let cutoff = now - windowSeconds
        let count = uniqueInferenceTimestampsSeconds.reversed().prefix(while: { $0 > cutoff }).count
        let span = min(windowSeconds, max(now - first, 0.001))
        return Double(count) / span
    }

    public func makeReport(
        computeUnits: String,
        uniqueFrameCount: Int,
        outputFrameCount: Int,
        poolAcquisitionCount: Int,
        distinctBuffersSeen: Int,
        sceneCutResetCount: Int,
        sourceDurationSeconds: Double,
        totalWallSeconds: Double
    ) -> BenchmarkReport {
        let sortedLatencies = uniqueInferenceLatenciesMs.sorted()
        let avg = sortedLatencies.isEmpty ? 0 : sortedLatencies.reduce(0, +) / Double(sortedLatencies.count)
        let median = Self.percentile(sortedLatencies, fraction: 0.5)
        let p95 = Self.percentile(sortedLatencies, fraction: 0.95)
        let rollingMin = Self.rollingFpsMin(timestamps: uniqueInferenceTimestampsSeconds, windowSeconds: 5.0)
        let rtf = sourceDurationSeconds > 0 ? totalWallSeconds / sourceDurationSeconds : 0

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        // macOS(Darwin)의 ru_maxrss는 **바이트** 단위다(Linux는 KB — 이식 시 혼동 주의, 이 프로젝트는 macOS 전용).
        let peakRSSMB = Double(usage.ru_maxrss) / (1024 * 1024)

        return BenchmarkReport(
            stageTotalsMs: stageTotalsMsAccumulator,
            uniqueInferenceAvgMs: avg,
            uniqueInferenceMedianMs: median,
            uniqueInferenceP95Ms: p95,
            rollingFpsMin5s: rollingMin,
            realTimeFactor: rtf,
            peakRSSMB: peakRSSMB,
            poolAcquisitionCount: poolAcquisitionCount,
            distinctBuffersSeen: distinctBuffersSeen,
            sceneCutResetCount: sceneCutResetCount,
            computeUnits: computeUnits,
            uniqueFrameCount: uniqueFrameCount,
            outputFrameCount: outputFrameCount,
            totalWallSeconds: totalWallSeconds,
            sourceDurationSeconds: sourceDurationSeconds
        )
    }

    private static func percentile(_ sortedValues: [Double], fraction: Double) -> Double {
        guard !sortedValues.isEmpty else { return 0 }
        let rank = Int((fraction * Double(sortedValues.count)).rounded(.up))
        let index = min(max(rank - 1, 0), sortedValues.count - 1)
        return sortedValues[index]
    }

    /// 5초 rolling 윈도우 각 위치의 fps(=윈도우 내 고유추론 개수 ÷ 5.0)를 계산해 그 중 최솟값을 반환한다
    /// — "5초 rolling throughput이 30fps 아래로 떨어지지 않는지" 게이트 판정용 (architecture.md §8).
    ///
    /// 윈도우는 **half-open** `(now-5, now]`다 — `t <= now-5`인 이벤트는 제외한다(리뷰 A10). 이전 버전은
    /// `now - t <= windowSeconds`(양끝 포함, closed)로 판정해, 정확히 30.0fps로 균일한 스트림에서도
    /// 5초 창에 151개 이벤트(150개가 아니라)가 잡혀 fps를 30.2로 과대 산출하는 경계 버그가 있었다.
    public static func rollingFpsMin(timestamps: [Double], windowSeconds: Double) -> Double {
        guard let first = timestamps.first else { return 0 }
        var minFps = Double.greatestFiniteMagnitude
        var left = 0
        var sawFullWindow = false
        for right in 0..<timestamps.count {
            let now = timestamps[right]
            // half-open 윈도우 하한 — t <= now-windowSeconds인 이벤트를 왼쪽에서 밀어낸다.
            while timestamps[left] <= now - windowSeconds {
                left += 1
            }
            // 판정 기준은 "collector 생성 후 절대 경과시간"이 아니라 "첫 고유추론 이후 실제로 windowSeconds만큼
            // 데이터가 쌓였는가"다. 모델 로드/최초 CoreImage(Metal shader) 컴파일 등 1회성 시작 지연이 첫
            // 이벤트 시각 자체를 5초 이후로 밀어내면, 절대시각 기준으로는 곧장 "가득 찬 윈도우"로 오판해
            // count=1인 첫 윈도우가 최솟값(예: 0.2fps)을 오염시킨다(실측 재현) — 정상 가동 중 처리량 저하와
            // 시작 지연을 반드시 구분해야 한다.
            guard now - first >= windowSeconds else { continue }
            sawFullWindow = true
            let count = right - left + 1
            minFps = min(minFps, Double(count) / windowSeconds)
        }
        if sawFullWindow { return minFps }
        // 전체 구간이 5초 미만인 짧은 입력 — 관측된 전체 구간 기준 평균 fps로 대체한다.
        guard let last = timestamps.last, last > first else {
            return Double(timestamps.count) / windowSeconds
        }
        return Double(timestamps.count) / (last - first)
    }
}
