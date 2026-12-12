// 장면전환(scene-cut) 감지 — MODEL INPUT 프레임(추론 전)의 32×32 다운샘플 luma 16-bin 히스토그램을
// 직전 "고유" 프레임과 L1 거리로 비교한다 (architecture.md A4, plan §5.5, 리뷰 C3).
import Accelerate
import CoreVideo
import Foundation

public final class SceneCutDetector {
    /// L1 거리 임계값(정규화 히스토그램 [0,2] 범위) — 방향: 값이 클수록 장면 전환 가능성↑, 이 값을
    /// 넘으면 컷으로 판정한다. 하드컷 2초 간격 fixtures/scenecut.mp4에서 전환 시점에만 정확히
    /// 트리거되고 fixtures/cfr30.mp4(그라디언트 모션)에서는 트리거되지 않도록 튜닝됨(통합 테스트로 검증).
    public static let threshold: Float = 0.8

    private let downsampleSide = 32
    private let binCount = 16
    private var previousHistogram: [Float]?
    /// scene-cut으로 판정되어 리셋이 트리거된 누적 횟수 — 통합 테스트/진단용 노출 카운터.
    public private(set) var resetCount = 0

    public init() {}

    /// 이번 프레임이 직전 "고유" 프레임 대비 scene-cut인지 판정한다. true를 반환하면 호출부
    /// (PipelineRunner)가 align/EMA **전에** `DepthPostProcessor.resetTemporalState()`를 호출해야
    /// 한다 (architecture.md A4: "align/EMA 전 검출·선reset").
    @discardableResult
    public func evaluate(modelInputBGRA buffer: CVPixelBuffer) -> Bool {
        let histogram = Self.luma16BinHistogram(bgraBuffer: buffer, downsampleSide: downsampleSide, binCount: binCount)
        defer { previousHistogram = histogram }

        guard let previous = previousHistogram else {
            return false // 첫 고유 프레임 — 비교 대상 없음, 컷 아님.
        }
        let distance = Self.l1Distance(histogram, previous)
        let isCut = distance > Self.threshold
        if isCut { resetCount += 1 }
        return isCut
    }

    /// 다음 evaluate 호출을 "첫 프레임"처럼 만든다(현재 파이프라인은 job당 인스턴스 1개라 보통 불필요하지만,
    /// 테스트에서 독립적인 시나리오를 구성할 때 사용).
    public func resetHistory() {
        previousHistogram = nil
    }

    /// 두 정규화 히스토그램(각 합=1, bin 수 동일) 간 L1 거리 — [0,2] 범위. 순수 함수, CVPixelBuffer 없이
    /// 단위 테스트 가능.
    public static func l1Distance(_ a: [Float], _ b: [Float]) -> Float {
        precondition(a.count == b.count, "히스토그램 bin 수가 달라야 함")
        var total: Float = 0
        for i in 0..<a.count {
            total += abs(a[i] - b[i])
        }
        return total
    }

    /// BGRA 버퍼를 32×32(기본)로 vImage 다운스케일한 뒤 luma(BT.601 근사: 0.299R+0.587G+0.114B)를
    /// 16-bin 정규화 히스토그램(합=1)으로 만든다. vImageScale_ARGB8888은 채널 순서에 무관하게 4×8bit
    /// interleaved 포맷을 리샘플하므로 BGRA에도 그대로 쓸 수 있다(채널 값 자체는 재배열하지 않음).
    /// 비용은 32×32=1024 픽셀 스캔뿐이라 매 고유 프레임 호출해도 무시할 수 있는 수준이다(리뷰 C3).
    /// public인 이유: 임계값 튜닝 진단과 단위 테스트가 히스토그램 자체를 직접 검사할 수 있게 하기 위함.
    public static func luma16BinHistogram(bgraBuffer: CVPixelBuffer, downsampleSide: Int, binCount: Int) -> [Float] {
        CVPixelBufferLockBaseAddress(bgraBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(bgraBuffer, .readOnly) }

        guard let srcBase = CVPixelBufferGetBaseAddress(bgraBuffer) else {
            return [Float](repeating: 0, count: binCount)
        }
        let srcWidth = CVPixelBufferGetWidth(bgraBuffer)
        let srcHeight = CVPixelBufferGetHeight(bgraBuffer)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(bgraBuffer)

        var srcVImage = vImage_Buffer(
            data: srcBase,
            height: vImagePixelCount(srcHeight),
            width: vImagePixelCount(srcWidth),
            rowBytes: srcBytesPerRow
        )

        let dstBytesPerRow = downsampleSide * 4
        var dstData = [UInt8](repeating: 0, count: downsampleSide * dstBytesPerRow)
        var histogram = [Float](repeating: 0, count: binCount)

        dstData.withUnsafeMutableBytes { dstRaw in
            var dstVImage = vImage_Buffer(
                data: dstRaw.baseAddress,
                height: vImagePixelCount(downsampleSide),
                width: vImagePixelCount(downsampleSide),
                rowBytes: dstBytesPerRow
            )
            let error = vImageScale_ARGB8888(&srcVImage, &dstVImage, nil, vImage_Flags(kvImageHighQualityResampling))
            guard error == kvImageNoError, let dstBaseRaw = dstRaw.baseAddress else { return }

            let dstBase = dstBaseRaw.assumingMemoryBound(to: UInt8.self)
            let pixelCount = downsampleSide * downsampleSide
            let binWidth: Float = 256.0 / Float(binCount)
            for i in 0..<pixelCount {
                let offset = i * 4
                // BGRA 순서 — 파이프라인 전체가 이 순서로 통일되어 있다(architecture.md).
                let b = Float(dstBase[offset + 0])
                let g = Float(dstBase[offset + 1])
                let r = Float(dstBase[offset + 2])
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                var bin = Int(luma / binWidth)
                if bin < 0 { bin = 0 }
                if bin >= binCount { bin = binCount - 1 }
                histogram[bin] += 1
            }
        }

        let total = histogram.reduce(0, +)
        guard total > 0 else { return histogram }
        for i in 0..<binCount { histogram[i] /= total }
        return histogram
    }
}
