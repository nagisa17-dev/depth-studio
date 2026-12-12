// 뎁스 후처리 상태 보유 클래스 — fp16 변환·새니타이즈·정규화(EMA)·per-pixel EMA·컬러맵 LUT·업스케일까지의
// CVPixelBuffer 파이프라인 (architecture.md §6 단계 1~7 전체 + 리뷰 A1/A12, B1/B2)
import Accelerate
import CoreImage
import CoreVideo
import Foundation

public enum PostProcessingError: Error, CustomStringConvertible {
    case poolCreationFailed
    case bufferAllocationFailed
    case unexpectedBufferSize
    case conversionFailed(Int)

    public var description: String {
        switch self {
        case .poolCreationFailed: return "픽셀버퍼 pool 생성 실패"
        case .bufferAllocationFailed: return "픽셀버퍼 할당 실패"
        case .unexpectedBufferSize: return "예상과 다른 버퍼 크기"
        case .conversionFailed(let code): return "fp16->f32 변환 실패 (vImage_Error=\(code))"
        }
    }
}

/// 모델 출력(OneComponent16Half, width×height 고정)을 받아 [0,1] 정규화 → per-pixel EMA smoothing →
/// invert → 컬러맵 BGRA → 업스케일까지 처리한다. 범위 EMA(`lo`/`hi`)와 per-pixel EMA 히스토리 상태를
/// 인스턴스가 들고 있으므로, 이 인스턴스의 `normalize(depthBuffer:smoothing:invert:)`는 **고유 추론
/// 프레임에서만** 호출해야 한다(복제 프레임에서 호출하면 시간적 상태가 잘못 갱신됨 — architecture.md A4).
public final class DepthPostProcessor {
    public let width: Int
    public let height: Int
    private let pixelCount: Int
    /// fp16→f32 변환 결과 + 정규화/smoothing/invert 결과를 담는 재사용 버퍼 (프레임마다 재할당하지 않음).
    private let floatBuffer: UnsafeMutablePointer<Float>
    /// per-pixel EMA(B2) "prev_out" 누산 버퍼 — 프레임마다 재할당하지 않는 단일 재사용 버퍼.
    private let perPixelEMABuffer: UnsafeMutablePointer<Float>
    private var perPixelEMAInitialized = false
    private var lo: Float?
    private var hi: Float?
    /// 범위 안정화 EMA 계수. 높을수록 현재 프레임 반영이 빠르고(반응성↑, 안정성↓), 낮을수록 과거 반영이
    /// 강하다(안정성↑, 반응 지연↑) — architecture.md §6 고정값.
    private static let alphaR: Float = 0.3
    private let colorPool: CVPixelBufferPool
    public private(set) var poolAcquisitionCount = 0
    /// 리뷰 A12 — 진짜 동시-생존 카운트(증가는 acquire, 감소는 deinit observer) 대신, 지금까지 본 버퍼의
    /// 서로 다른 주소(ObjectIdentifier)를 최대 64개까지 추적해 그 개수를 pool의 "실질 순환 크기"
    /// 근사치로 보고한다. L-006과 달리 여기서는 주소 재사용이 "충돌 오탐"이 아니라 "정상적으로 같은
    /// 슬롯이 재사용됨"이라는 의도된 신호이므로 안전하다(정확성 게이트가 아니라 진단 지표).
    private var distinctBufferIdentifiers: Set<ObjectIdentifier> = []
    private static let distinctBuffersCap = 64
    public var distinctBuffersSeen: Int { distinctBufferIdentifiers.count }

    /// 비유한(NaN/Inf) 전체 프레임 폴백 발생 시 job당 1회만 경고를 내보내기 위한 플래그.
    private var didEmitAllNonFiniteWarning = false
    /// 경고 이벤트 훅 — 상위(PipelineRunner)가 CLI stderr 로그 또는 IPC WarningEvent로 연결한다.
    /// 기본 nil이면 조용히 무시한다(단위 테스트 등 경고 채널이 필요 없는 호출자를 위함).
    public var onWarning: ((_ code: String, _ message: String) -> Void)?

    public struct Diagnostics {
        public let p2: Float
        public let p98: Float
        public let lo: Float
        public let hi: Float
        /// 이번 프레임이 "유한값 전무" 폴백 경로(mid-gray 0.5)를 탔는지 — 테스트/진단용.
        public let usedAllNonFiniteFallback: Bool
    }

    public init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        self.pixelCount = width * height
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: pixelCount)
        buffer.initialize(repeating: 0, count: pixelCount)
        self.floatBuffer = buffer

        let emaBuffer = UnsafeMutablePointer<Float>.allocate(capacity: pixelCount)
        emaBuffer.initialize(repeating: 0, count: pixelCount)
        self.perPixelEMABuffer = emaBuffer

        let poolAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, poolAttrs as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let createdPool = pool else {
            throw PostProcessingError.poolCreationFailed
        }
        self.colorPool = createdPool
    }

    deinit {
        floatBuffer.deallocate()
        perPixelEMABuffer.deallocate()
    }

    /// scene-cut 감지 시 호출 — 범위 EMA(lo/hi)와 per-pixel EMA 히스토리를 모두 초기화 상태로 되돌린다.
    /// 다음 고유 프레임은 "첫 프레임"과 동일하게 그대로 초기화된다 (architecture.md A4: align/EMA 전 선reset).
    public func resetTemporalState() {
        lo = nil
        hi = nil
        perPixelEMAInitialized = false
    }

    /// fp16 depth 버퍼를 Float32로 변환 → 새니타이즈 → 히스토그램 p2/p98 → 범위 EMA 갱신 → 정규화+clamp
    /// → per-pixel EMA(smoothing) → (선택)invert. 결과는 내부 `floatBuffer`에 [0,1] 범위로 남는다
    /// (`renderBGRA(style:)`가 이어서 소비한다).
    /// - Parameter smoothing: 사용자 slider 0.0~0.95. 0이면 per-pixel EMA는 항등 경로를 탄다 (B2).
    @discardableResult
    public func normalize(depthBuffer: CVPixelBuffer, smoothing: Float, invert: Bool) throws -> Diagnostics {
        guard CVPixelBufferGetWidth(depthBuffer) == width, CVPixelBufferGetHeight(depthBuffer) == height else {
            throw PostProcessingError.unexpectedBufferSize
        }

        CVPixelBufferLockBaseAddress(depthBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthBuffer, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(depthBuffer) else {
            throw PostProcessingError.bufferAllocationFailed
        }
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(depthBuffer)

        // 1) fp16 -> f32 (vImage, 재사용 버퍼로) — architecture.md §6 단계 1.
        var srcVImageBuffer = vImage_Buffer(
            data: srcBase,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: srcBytesPerRow
        )
        var dstVImageBuffer = vImage_Buffer(
            data: floatBuffer,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * MemoryLayout<Float>.size
        )
        let convertError = vImageConvert_Planar16FtoPlanarF(&srcVImageBuffer, &dstVImageBuffer, 0)
        guard convertError == kvImageNoError else {
            throw PostProcessingError.conversionFailed(Int(convertError))
        }

        let bufferPointer = UnsafeMutableBufferPointer(start: floatBuffer, count: pixelCount)

        // 1.5) 비정상값(NaN/±Inf) 새니타이즈 — 모델이 이따금 비유한 fp16 값을 낼 수 있다(리뷰 A1 BLOCKER).
        let sanitizeResult = DepthMath.sanitizeNonFinite(bufferPointer)
        if sanitizeResult.allNonFinite {
            // 유한값이 전혀 없는 프레임 — 결정적 mid-gray(0.5 정규화) 폴백 + job당 1회 경고.
            // lo/hi/per-pixel EMA 상태는 전혀 건드리지 않는다 — 다음 유한 프레임이 "이 프레임이 없었던
            // 것처럼" 직전 정상 상태에서 그대로 이어가야 한다(EMA 복구 보장).
            var half: Float = 0.5
            vDSP_vfill(&half, floatBuffer, 1, vDSP_Length(pixelCount))
            if !didEmitAllNonFiniteWarning {
                didEmitAllNonFiniteWarning = true
                onWarning?(
                    "non_finite_frame",
                    "모델 출력 프레임에 유한(finite)값이 전혀 없어 중간 회색(0.5)으로 대체했습니다."
                )
            }
            return Diagnostics(p2: 0.5, p98: 0.5, lo: lo ?? 0.5, hi: hi ?? 0.5, usedAllNonFiniteFallback: true)
        }

        // 2) 1024-bin 히스토그램 p2/p98 근사 (단순 min/max 금지 — plan §5.5).
        let (p2, p98) = DepthMath.percentiles(UnsafeBufferPointer(bufferPointer))

        // 3) 범위 안정화 EMA — 이 메서드가 고유 프레임에서만 호출된다는 전제 하에 여기서 갱신한다 (A4).
        let newLo = DepthMath.emaStep(current: p2, previous: lo, alpha: Self.alphaR)
        let newHi = DepthMath.emaStep(current: p98, previous: hi, alpha: Self.alphaR)
        lo = newLo
        hi = newHi

        // 4) 정규화+clamp.
        DepthMath.normalizeClamp(bufferPointer, lo: newLo, hi: newHi)

        // 5) per-pixel EMA(사용자 smoothing) — 고유 프레임에서만 갱신 (B2, architecture.md §6 단계 5).
        applyPerPixelEMA(smoothing: smoothing)

        // 6) invert(선택, per-pixel EMA 이후·LUT 이전에 적용 — architecture.md §6 단계 6).
        if invert {
            DepthMath.invert(bufferPointer)
        }

        return Diagnostics(p2: p2, p98: p98, lo: newLo, hi: newHi, usedAllNonFiniteFallback: false)
    }

    /// `out = (1-s)·d' + s·prev_out` — float32 누산 버퍼 1개(`perPixelEMABuffer`) 재사용, 고유 프레임만
    /// 갱신한다(B2). smoothing<=0이면 블렌딩 계산 자체를 건너뛰어 항등 경로를 보장한다("s=0 bypasses
    /// cleanly" — 부동소수 연산으로 우회하지 않고 아예 건너뛴다).
    private func applyPerPixelEMA(smoothing: Float) {
        guard perPixelEMAInitialized else {
            // 첫 고유 프레임(또는 scene-cut 직후 리셋) — 그대로 초기화 (범위 EMA와 동일 정책).
            memcpy(perPixelEMABuffer, floatBuffer, pixelCount * MemoryLayout<Float>.stride)
            perPixelEMAInitialized = true
            return
        }
        guard smoothing > 0 else {
            // s=0: 항등 경로. floatBuffer(d')는 그대로 두고, 히스토리만 이번 프레임 결과로 갱신한다.
            memcpy(perPixelEMABuffer, floatBuffer, pixelCount * MemoryLayout<Float>.stride)
            return
        }
        var oneMinusS = 1 - smoothing
        var sCoeff = smoothing
        let count = vDSP_Length(pixelCount)
        // floatBuffer(d') *= (1-s)
        vDSP_vsmul(floatBuffer, 1, &oneMinusS, floatBuffer, 1, count)
        // floatBuffer = perPixelEMABuffer*s + floatBuffer  (vDSP_vsma: D = A*B + C)
        vDSP_vsma(perPixelEMABuffer, 1, &sCoeff, floatBuffer, 1, floatBuffer, 1, count)
        // 다음 프레임을 위해 히스토리 갱신.
        memcpy(perPixelEMABuffer, floatBuffer, pixelCount * MemoryLayout<Float>.stride)
    }

    /// 정규화된 내부 floatBuffer를 지정 컬러맵으로 모델 해상도 BGRA 버퍼에 렌더링한다 (B1).
    /// gray는 LUT 없이 `(v,v,v)` 3채널 복제, inferno/viridis는 `ColormapLUT`의 256엔트리 테이블을 쓴다.
    public func renderBGRA(style: Colormap) throws -> CVPixelBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, colorPool, &pixelBufferOut)
        guard status == kCVReturnSuccess, let buffer = pixelBufferOut else {
            throw PostProcessingError.bufferAllocationFailed
        }
        poolAcquisitionCount += 1
        if distinctBufferIdentifiers.count < Self.distinctBuffersCap {
            distinctBufferIdentifiers.insert(ObjectIdentifier(buffer))
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw PostProcessingError.bufferAllocationFailed
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        switch style {
        case .gray:
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                let rowFloatOffset = y * width
                for x in 0..<width {
                    let normalized = floatBuffer[rowFloatOffset + x]
                    let gray = UInt8(max(0, min(255, (normalized * 255).rounded())))
                    let offset = x * 4
                    row[offset + 0] = gray // B
                    row[offset + 1] = gray // G
                    row[offset + 2] = gray // R
                    row[offset + 3] = 255  // A
                }
            }
        case .inferno, .viridis:
            let lut = style == .inferno ? ColormapLUT.infernoBGR : ColormapLUT.viridisBGR
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                let rowFloatOffset = y * width
                for x in 0..<width {
                    let normalized = floatBuffer[rowFloatOffset + x]
                    let entry = lut[ColormapLUT.index(forNormalized: normalized)]
                    let offset = x * 4
                    row[offset + 0] = entry.b
                    row[offset + 1] = entry.g
                    row[offset + 2] = entry.r
                    row[offset + 3] = 255
                }
            }
        }
        return buffer
    }

    /// 모델 해상도(width×height) 컬러 BGRA를 출력 해상도로 업스케일해 outputBuffer에 렌더링한다.
    /// 원본 표시 AR로 되돌리는 비균등 stretch다(depth는 per-pixel이라 왜곡 무해 — architecture.md §4/§6).
    /// CIContext는 Preprocess 단계와 공유되는 단일 인스턴스를 그대로 전달받는다(중복 생성 금지).
    public func upscale(_ smallBGRA: CVPixelBuffer, into outputBuffer: CVPixelBuffer, ciContext: CIContext) {
        let outW = CVPixelBufferGetWidth(outputBuffer)
        let outH = CVPixelBufferGetHeight(outputBuffer)
        let scaleX = CGFloat(outW) / CGFloat(width)
        let scaleY = CGFloat(outH) / CGFloat(height)
        let ciImage = CIImage(cvPixelBuffer: smallBGRA).transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        ciContext.render(ciImage, to: outputBuffer)
    }
}
