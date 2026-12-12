// 뎁스 후처리 순수 수학 함수 — CVPixelBuffer 의존성 없이 Float 버퍼만으로 동작 (단위 테스트 가능)
import Accelerate
import Foundation

/// architecture.md §6 단계 2~4·6의 순수 로직. 모든 통계·누산은 Float32 (§6 서두).
public enum DepthMath {
    /// fp16→f32 변환 직후 비정상값(NaN/±Inf) 새니타이즈 — in-place로 "이 프레임의 유한 최솟값"으로 치환한다
    /// (리뷰 A1). vDSP_minv/maxv는 NaN이 섞이면 결과가 신뢰할 수 없으므로 수동 스캔으로 계산한다(버퍼가
    /// 모델 해상도 1프레임 분량이라 비용은 무시할 수 있는 수준).
    /// - Returns: `hadNonFinite`=이 프레임에 비유한값이 하나라도 있었는지, `allNonFinite`=유한값이 전혀
    ///   없었는지(이 경우 버퍼는 치환되지 않은 채로 남는다 — 호출부가 mid-gray 폴백을 채워야 한다).
    @discardableResult
    public static func sanitizeNonFinite(_ values: UnsafeMutableBufferPointer<Float>) -> (hadNonFinite: Bool, allNonFinite: Bool) {
        guard values.count > 0, let base = values.baseAddress else { return (false, false) }

        var finiteMin: Float = .greatestFiniteMagnitude
        var hasFinite = false
        var hadNonFinite = false
        for i in 0..<values.count {
            let v = base[i]
            if v.isFinite {
                if v < finiteMin { finiteMin = v }
                hasFinite = true
            } else {
                hadNonFinite = true
            }
        }

        guard hasFinite else {
            // 유한값이 전혀 없음 — 치환 기준값 자체가 없으므로 버퍼를 건드리지 않는다(호출부 폴백 책임).
            return (hadNonFinite, true)
        }
        if hadNonFinite {
            for i in 0..<values.count where !base[i].isFinite {
                base[i] = finiteMin
            }
        }
        return (hadNonFinite, false)
    }

    /// 1024-bin 고정 히스토그램으로 p2/p98을 근사한다 — 프레임 단순 min/max 정규화 금지 (plan §5.5).
    /// 빈 경계는 [min, max] 선형 분할이며, 각 percentile은 누적분포가 목표 비율을 처음 넘는 bin의
    /// 상한 경계값으로 근사한다.
    ///
    /// 정상 경로는 `sanitizeNonFinite`가 먼저 호출돼 입력에 비유한값이 없다는 전제이지만, 이 함수는
    /// 독립적으로 호출돼도 안전해야 한다 — vDSP_minv/maxv 결과가 비유한이면 수동 재계산으로 폴백한다
    /// (리뷰 A1: "guard percentiles against non-finite min/max").
    public static func percentiles(_ values: UnsafeBufferPointer<Float>, binCount: Int = 1024) -> (p2: Float, p98: Float) {
        let count = values.count
        guard count > 0, let base = values.baseAddress else { return (0, 0) }

        var minV: Float = 0
        var maxV: Float = 0
        vDSP_minv(base, 1, &minV, vDSP_Length(count))
        vDSP_maxv(base, 1, &maxV, vDSP_Length(count))

        guard minV.isFinite, maxV.isFinite else {
            var manualMin: Float = .greatestFiniteMagnitude
            var manualMax: Float = -.greatestFiniteMagnitude
            var foundFinite = false
            for i in 0..<count {
                let v = base[i]
                guard v.isFinite else { continue }
                foundFinite = true
                if v < manualMin { manualMin = v }
                if v > manualMax { manualMax = v }
            }
            guard foundFinite else { return (0, 0) }
            return percentilesGivenRange(base, count: count, minV: manualMin, maxV: manualMax, binCount: binCount)
        }

        return percentilesGivenRange(base, count: count, minV: minV, maxV: maxV, binCount: binCount)
    }

    /// `percentiles(_:binCount:)`의 히스토그램 본체 — min/max가 이미 유한임이 보장된 뒤 호출된다.
    private static func percentilesGivenRange(
        _ base: UnsafePointer<Float>, count: Int, minV: Float, maxV: Float, binCount: Int
    ) -> (p2: Float, p98: Float) {
        // 퇴화 케이스(전 픽셀 동일값) — 분모 0 방지, min=max를 그대로 반환.
        guard maxV > minV else { return (minV, maxV) }

        let binWidth = (maxV - minV) / Float(binCount)
        var histogram = [Int](repeating: 0, count: binCount)
        for i in 0..<count {
            // base[i]가 비유한이면(percentiles가 sanitize 없이 직접 호출된 방어 경로) 해당 픽셀은
            // 히스토그램 집계에서 제외한다 — bin 계산 자체가 NaN을 낳는 것을 막는다.
            guard base[i].isFinite else { continue }
            var bin = Int((base[i] - minV) / binWidth)
            if bin < 0 { bin = 0 }
            if bin >= binCount { bin = binCount - 1 }
            histogram[bin] += 1
        }

        let targetP2 = Double(count) * 0.02
        let targetP98 = Double(count) * 0.98

        var cumulative = 0
        var p2Value = minV
        var p98Value = maxV
        var foundP2 = false
        for i in 0..<binCount {
            cumulative += histogram[i]
            let binUpperEdge = minV + Float(i + 1) * binWidth
            if !foundP2, Double(cumulative) >= targetP2 {
                p2Value = binUpperEdge
                foundP2 = true
            }
            if Double(cumulative) >= targetP98 {
                p98Value = binUpperEdge
                break
            }
        }
        return (min(max(p2Value, minV), maxV), min(max(p98Value, minV), maxV))
    }

    /// 범위 안정화 EMA 한 스텝: `lo_t = α·현재값 + (1-α)·lo_(t-1)`. previous가 nil이면(첫 프레임/scene-cut 직후)
    /// 그대로 초기화한다 (architecture.md §6 단계 3).
    /// previous가 비유한(NaN/Inf)이면 오염된 과거 상태로 간주해 current로 리셋한다 — 비유한 상태가 이후
    /// 프레임으로 전파되지 않게 막는 가드다 (리뷰 A1).
    public static func emaStep(current: Float, previous: Float?, alpha: Float) -> Float {
        guard let previous, previous.isFinite else { return current }
        return alpha * current + (1 - alpha) * previous
    }

    /// `d' = clamp((d - lo) / (hi - lo), 0, 1)` — in-place 정규화 (architecture.md §6 단계 4).
    public static func normalizeClamp(_ values: UnsafeMutableBufferPointer<Float>, lo: Float, hi: Float) {
        guard values.count > 0, let base = values.baseAddress else { return }
        let count = vDSP_Length(values.count)
        let range = hi - lo
        guard range > 0 else {
            // 퇴화 케이스(lo==hi) — 0 나눗셈 대신 중간값(0.5)으로 채운다.
            var half: Float = 0.5
            vDSP_vfill(&half, base, 1, count)
            return
        }
        var invRange = 1 / range
        var negLoScaled = -lo / range
        // out = in*invRange + (-lo*invRange) = (in-lo)/range
        vDSP_vsmsa(base, 1, &invRange, &negLoScaled, base, 1, count)
        var low: Float = 0
        var high: Float = 1
        vDSP_vclip(base, 1, &low, &high, base, 1, count)
    }

    /// 정규화 후 반전: `out = 1 - d` (architecture.md §6 단계 6).
    public static func invert(_ values: UnsafeMutableBufferPointer<Float>) {
        guard values.count > 0, let base = values.baseAddress else { return }
        var negOne: Float = -1
        var one: Float = 1
        vDSP_vsmsa(base, 1, &negOne, &one, base, 1, vDSP_Length(values.count))
    }
}
