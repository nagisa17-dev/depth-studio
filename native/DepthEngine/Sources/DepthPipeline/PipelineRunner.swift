// 전체 처리 파이프라인 조립부 — probe→sampler→preprocess→scene-cut→infer→postprocess(EMA/컬러맵)→encode
// →preview 직렬 루프 (architecture.md §0/§8, 리뷰 A1/A4/A5/A7/A13/C3, B1/B2/B4)
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import IPCProtocol
import MediaIO
import ModelRuntime
import PostProcessing
import UniformTypeIdentifiers

/// `depth-engine run`의 실행 옵션.
public struct RunOptions {
    public let inputURL: URL
    public let outputURL: URL
    public let modelURL: URL
    public let maxSide: Int
    public let computeUnits: ComputeUnitsOption
    public let style: Colormap
    public let invert: Bool
    /// 사용자 smoothing slider 0.0~0.95 (B2).
    public let smoothing: Double
    /// 0=off, 2 또는 5 권장(plan §5.6). run 서브커맨드 기본값은 0(개발/벤치 편의 — 명시적 opt-in).
    public let previewFps: Int
    public let overlap: Int

    public init(
        inputURL: URL,
        outputURL: URL,
        modelURL: URL,
        maxSide: Int = 768,
        computeUnits: ComputeUnitsOption = .all,
        style: Colormap = .gray,
        invert: Bool = false,
        smoothing: Double = 0.35,
        previewFps: Int = 0,
        overlap: Int = 0
    ) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.modelURL = modelURL
        self.maxSide = maxSide
        self.computeUnits = computeUnits
        self.style = style
        self.invert = invert
        self.smoothing = smoothing
        self.previewFps = previewFps
        self.overlap = overlap
    }
}

/// 처리 중 진행 상황 스냅숏 — IPC ProgressEvent/CLI 로그가 그대로 소비한다 (B5).
public struct ProgressUpdate: Sendable {
    /// "processing" | "finalizing" | "verifying" (F7) — IPCServer가 그대로 ProgressEvent.phase로 실어보낸다.
    public let phase: String
    /// 레거시 별칭(outputCompleted와 동일) — 하위 호환용.
    public let completed: Int
    public let total: Int
    /// 고유(추론) 프레임 진행 (F8).
    public let uniqueCompleted: Int
    /// 출력 프레임 진행(복제 포함) — completed와 동일값.
    public let outputCompleted: Int
    public let inferenceFps: Double
    public let outputFps: Double
    public let etaSeconds: Double
}

/// FrameReader가 읽은 소스 프레임 1개 — `Sampler<Frame: AnyObject>`의 Frame으로 쓰이는 불투명 참조.
/// 참조 동일성(===)만으로 "같은 소스 프레임"인지 비교되므로 별도 Equatable 구현은 불필요하다.
final class SourceVideoFrame {
    let pixelBuffer: CVPixelBuffer
    let pts: CMTime
    init(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.pts = pts
    }
}

/// 전체 스테이지를 프레임 단위로 순차 연결한다. Phase 1은 `--overlap` 값과 무관하게 항상 직렬 실행이다
/// (architecture.md §0: "Phase 1 executes this strictly serially per frame (baseline)").
public final class PipelineRunner {
    public static let outputFPS: Int32 = 30
    /// progress 이벤트 최소 발행 간격 (리뷰 B5: "progress events ≥ every 500ms").
    private static let progressIntervalSeconds: Double = 0.5
    /// preview 자동 축소(B6) 판정을 재확인하는 주기 — 소스 프레임 30개(대략 1초 분량)마다.
    private static let autoDegradeCheckIntervalFrames = 30

    public init() {}

    /// - Parameters:
    ///   - cancellationToken: SIGINT/SIGTERM 등에서 취소를 신호하는 토큰(리뷰 A4). nil이면 취소 불가.
    ///   - onWarning: 비치명 경고 훅(리뷰 A1) — CLI stderr 로그 또는 IPC WarningEvent로 연결.
    ///   - onProgress: 500ms 이상 간격으로 호출되는 진행 상황 콜백(B5).
    ///   - onPreviewFrame: JPEG 인코딩된 미리보기 프레임 바이트 싱크(B4). nil이면 폐기(--preview-sim처럼
    ///     비용만 측정하고 실제 소비자가 없는 경우).
    public func run(
        options: RunOptions,
        cancellationToken: CancellationToken? = nil,
        onWarning: ((_ code: String, _ message: String) -> Void)? = nil,
        onProgress: ((ProgressUpdate) -> Void)? = nil,
        onPreviewFrame: ((Data) -> Void)? = nil
    ) async throws -> BenchmarkReport {
        let overallStart = DispatchTime.now()
        let collector = BenchmarkCollector()

        // 1) probe — PAR/no-track/unsupported-codec 오류는 probe() 내부에서 구조화 오류로 던져진다.
        let probeResult = try await AssetProber().probe(url: options.inputURL)

        // HDR REJECT 정책 확정(synthesis A5) — Phase 2는 지원 대신 명시 거부한다 (리뷰 A5).
        guard !probeResult.isHDR else {
            throw EngineError(
                code: .hdrUnsupported,
                messageKo: "HDR(PQ/HLG) 입력은 아직 지원하지 않습니다.",
                recovery: "영상을 SDR(BT.709)로 변환한 뒤 다시 시도하세요."
            )
        }

        // 2) 출력 해상도 (원본 표시 AR 유지, 최대변 clamp, 짝수 강제, 업스케일 금지 — architecture.md §4)
        let (outputWidth, outputHeight) = Self.outputSize(
            displayWidth: probeResult.displayWidth,
            displayHeight: probeResult.displayHeight,
            maxSide: options.maxSide
        )

        // 3) 모델 로드 (+warm-up)
        let model = try DepthModel(modelURL: options.modelURL, computeUnits: options.computeUnits)

        // 4) 소스 리더
        let asset = AVURLAsset(url: options.inputURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw EngineError(
                code: .noVideoTrack,
                messageKo: "비디오 트랙을 다시 찾을 수 없습니다.",
                recovery: "다시 시도하세요."
            )
        }
        let frameReader = try FrameReader(asset: asset, track: track)

        // 5) 전처리/후처리 + 공유 CIContext(Metal) — Preprocess와 PostProcess 업스케일/preview가 하나를 공유한다.
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let preprocessor = try FramePreprocessor(modelInputWidth: model.inputWidth, modelInputHeight: model.inputHeight)
        let postProcessor = try DepthPostProcessor(width: model.inputWidth, height: model.inputHeight)
        postProcessor.onWarning = onWarning
        let sceneCutDetector = SceneCutDetector()
        let smoothingF = Float(options.smoothing)

        // 6) 인코더 (디스크 사전확인 포함)
        let estimatedBytes = Self.estimatedOutputBytes(durationSeconds: probeResult.durationSeconds)
        let encoder = try VideoEncoder(
            outputURL: options.outputURL,
            width: outputWidth,
            height: outputHeight,
            fps: Self.outputFPS,
            estimatedOutputBytes: estimatedBytes,
            cancellationToken: cancellationToken
        )

        // preview 스로틀러(B4) — previewFps<=0이면 nil(완전 비활성화, offer 호출 자체를 생략).
        var currentPreviewFps = options.previewFps
        let previewThrottler: PreviewThrottler? = options.previewFps > 0
            ? PreviewThrottler(
                previewFps: options.previewFps,
                encode: { buffer in Self.encodePreviewJPEG(buffer, ciContext: ciContext) },
                onFrame: onPreviewFrame ?? { _ in }
            )
            : nil

        // 7) 30fps CFR 샘플러
        let sampler = Sampler<SourceVideoFrame>(durationSeconds: probeResult.durationSeconds)

        var uniqueCount = 0
        var lastAppendedBuffer: CVPixelBuffer?
        var emitError: Error?
        var completedOutputFrames = 0
        var lastProgressEmitTime = DispatchTime.now()

        func maybeEmitProgress(phase: String, force: Bool = false) {
            guard let onProgress else { return }
            let now = DispatchTime.now()
            let sinceLastSeconds = Double(now.uptimeNanoseconds - lastProgressEmitTime.uptimeNanoseconds) / 1_000_000_000
            guard force || sinceLastSeconds >= Self.progressIntervalSeconds else { return }
            lastProgressEmitTime = now
            let total = sampler.outputCount
            let elapsedTotal = collector.elapsedSeconds()
            let eta = (completedOutputFrames > 0 && completedOutputFrames < total)
                ? max(0, elapsedTotal * Double(total - completedOutputFrames) / Double(completedOutputFrames))
                : 0
            onProgress(ProgressUpdate(
                phase: phase,
                completed: completedOutputFrames,
                total: total,
                // F8: 고유 추론 진행(uniqueCount)과 출력 프레임 진행(completedOutputFrames)을 따로 보고한다 —
                // 24/25fps 등 소스가 출력보다 느린 입력에서는 같은 고유 프레임이 여러 출력 슬롯에 복제되므로 서로 다르다.
                uniqueCompleted: uniqueCount,
                outputCompleted: completedOutputFrames,
                inferenceFps: collector.currentRollingFps(),
                outputFps: Double(Self.outputFPS),
                etaSeconds: eta
            ))
        }

        func handleEmission(_ emission: SamplerEmission<SourceVideoFrame>) {
            guard emitError == nil else { return }
            let presentationTime = CMTime(value: Int64(emission.index), timescale: Self.outputFPS)
            do {
                let outputBuffer: CVPixelBuffer
                if emission.isUnique {
                    uniqueCount += 1

                    let preprocessStart = DispatchTime.now()
                    let modelInput = try preprocessor.preprocess(
                        sourceBuffer: emission.frame.pixelBuffer,
                        preferredTransform: probeResult.preferredTransform.cgAffineTransform,
                        displayWidth: probeResult.displayWidth,
                        displayHeight: probeResult.displayHeight,
                        ciContext: ciContext
                    )
                    collector.recordStage("preprocess", milliseconds: Self.milliseconds(since: preprocessStart))

                    // C3: scene-cut은 MODEL INPUT 프레임으로, 추론/align/EMA **전에** 판정하고 선reset한다.
                    if sceneCutDetector.evaluate(modelInputBGRA: modelInput) {
                        postProcessor.resetTemporalState()
                    }

                    let inferStart = DispatchTime.now()
                    let depthBuffer = try model.predict(pixelBuffer: modelInput)
                    let inferMs = Self.milliseconds(since: inferStart)
                    collector.recordStage("infer", milliseconds: inferMs)
                    collector.recordUniqueInference(milliseconds: inferMs)

                    let postStart = DispatchTime.now()
                    try postProcessor.normalize(depthBuffer: depthBuffer, smoothing: smoothingF, invert: options.invert)
                    let smallColor = try postProcessor.renderBGRA(style: options.style)
                    collector.recordStage("post", milliseconds: Self.milliseconds(since: postStart))

                    let encodeStart = DispatchTime.now()
                    let newOutputBuffer = try encoder.makeOutputPixelBuffer()
                    postProcessor.upscale(smallColor, into: newOutputBuffer, ciContext: ciContext)
                    try encoder.appendUniqueFrame(newOutputBuffer, presentationTime: presentationTime, frameIndex: emission.index)
                    collector.recordStage("encode", milliseconds: Self.milliseconds(since: encodeStart))

                    lastAppendedBuffer = newOutputBuffer
                    outputBuffer = newOutputBuffer
                } else {
                    guard let lastAppendedBuffer else {
                        throw EngineError(
                            code: .encodeFailed,
                            messageKo: "복제할 이전 출력 버퍼가 없습니다.",
                            recovery: "다시 시도하세요.",
                            frameIndex: emission.index
                        )
                    }
                    let encodeStart = DispatchTime.now()
                    try encoder.appendDuplicateFrame(lastAppendedBuffer, presentationTime: presentationTime, frameIndex: emission.index)
                    collector.recordStage("encode", milliseconds: Self.milliseconds(since: encodeStart))
                    outputBuffer = lastAppendedBuffer
                }

                completedOutputFrames += 1
                previewThrottler?.offer(outputBuffer, nowSeconds: collector.elapsedSeconds())
                maybeEmitProgress(phase: "processing")
            } catch {
                emitError = error
            }
        }

        do {
            var reachedEnd = false
            var sourceFrameCount = 0
            while !reachedEnd {
                try autoreleasepool {
                    // A4: 취소는 매 프레임 반복의 맨 위에서 확인한다.
                    if let cancellationToken, cancellationToken.isCancelled {
                        throw EngineError(
                            code: .cancelled,
                            messageKo: "사용자 요청으로 취소되었습니다.",
                            recovery: "다시 시작하세요."
                        )
                    }
                    let decodeStart = DispatchTime.now()
                    guard let (pts, pixelBuffer) = try frameReader.nextFrame() else {
                        reachedEnd = true
                        return
                    }
                    sourceFrameCount += 1
                    collector.recordStage("decode", milliseconds: Self.milliseconds(since: decodeStart))
                    let sourceFrame = SourceVideoFrame(pixelBuffer: pixelBuffer, pts: pts)
                    sampler.feed(pts: pts, frame: sourceFrame, emit: handleEmission)

                    // B6: preview 자동 축소 — 처리량이 목표 대비 5% 넘게 저하되면 5fps→2fps로 낮춘다.
                    if previewThrottler != nil, sourceFrameCount % Self.autoDegradeCheckIntervalFrames == 0 {
                        let measured = collector.currentRollingFps()
                        let degraded = PreviewThrottler.autoDegradedFps(currentFps: currentPreviewFps, measuredThroughputFps: measured)
                        if degraded != currentPreviewFps {
                            currentPreviewFps = degraded
                            previewThrottler?.updateFps(degraded)
                        }
                    }
                }
                if let emitError { throw emitError }
            }

            // A7: decode-zero 가드 — 유효 프레임을 하나도 못 읽었으면 encoder.finish() 전에 실패시킨다.
            guard sourceFrameCount > 0 else {
                throw EngineError(
                    code: .decodeFailed,
                    messageKo: "소스에서 유효한 프레임을 하나도 읽지 못했습니다.",
                    recovery: "파일이 손상되지 않았는지 확인하세요."
                )
            }

            autoreleasepool {
                sampler.finish(emit: handleEmission)
            }
            if let emitError { throw emitError }
        } catch {
            frameReader.cancelReading()
            encoder.cancelAndCleanup()
            throw error
        }

        maybeEmitProgress(phase: "processing", force: true)

        // F7: finalize(endSession~finishWriting~검증~rename) 진입 — 이 지점을 취소 커밋 지점으로 고정한다.
        // 이후 cancel 요청은 IPCServer가 isCommitted를 보고 무시(경고만)하도록 한다.
        cancellationToken?.markCommitted()

        // encoder.finish()는 실패 시 자체적으로 partial 파일을 정리하므로 별도 cleanup이 불필요하다.
        try await encoder.finish(
            outputFrameCount: sampler.outputCount,
            fps: Self.outputFPS,
            sourceDurationSeconds: probeResult.durationSeconds,
            onPhaseChange: { phase in
                maybeEmitProgress(phase: phase, force: true)
            }
        )

        let totalWallSeconds = Self.milliseconds(since: overallStart) / 1000.0
        return collector.makeReport(
            computeUnits: options.computeUnits.rawValue,
            uniqueFrameCount: uniqueCount,
            outputFrameCount: sampler.outputCount,
            poolAcquisitionCount: preprocessor.poolAcquisitionCount + postProcessor.poolAcquisitionCount + encoder.poolAcquisitionCount,
            distinctBuffersSeen: preprocessor.distinctBuffersSeen + postProcessor.distinctBuffersSeen + encoder.distinctBuffersSeen,
            sceneCutResetCount: sceneCutDetector.resetCount,
            sourceDurationSeconds: probeResult.durationSeconds,
            totalWallSeconds: totalWallSeconds
        )
    }

    private static func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    /// 원본 표시 AR 유지, 최대변 maxSide로 clamp(업스케일은 하지 않음 — 소스보다 큰 출력을 만들지 않는다),
    /// 양변 짝수 강제 (architecture.md §4). `maxSide == 0`은 "원본 해상도 유지(리사이즈 없음)" sentinel —
    /// 짝수 강제만 적용한다 (IPC 프로토콜 확장, JobSettings.maxSide).
    static func outputSize(displayWidth: Int, displayHeight: Int, maxSide: Int) -> (width: Int, height: Int) {
        let longSide = max(displayWidth, displayHeight)
        let scale = maxSide == 0 ? 1.0 : min(1.0, Double(maxSide) / Double(longSide))
        var outW = Int((Double(displayWidth) * scale).rounded())
        var outH = Int((Double(displayHeight) * scale).rounded())
        if outW % 2 != 0 { outW -= 1 }
        if outH % 2 != 0 { outH -= 1 }
        return (max(outW, 2), max(outH, 2))
    }

    /// 디스크 사전확인용 대략적 예상 크기 — 5 Mbps(625,000 B/s) × duration × 1.2 안전마진 (리뷰 A13).
    /// public인 이유는 테스트가 공식을 직접 검증할 수 있게 하기 위함.
    public static func estimatedOutputBytes(durationSeconds: Double) -> Int64 {
        let assumedBytesPerSecond: Double = 625_000 // 5 Mbps
        let marginMultiplier: Double = 1.2
        return Int64((durationSeconds * assumedBytesPerSecond * marginMultiplier).rounded())
    }

    /// B4 미리보기 JPEG 인코딩 — 최대변 640px로 다운스케일 후 ImageIO JPEG(quality 0.7)로 인코딩한다.
    /// 실패(드문 렌더 오류 등)하면 nil을 반환해 PreviewThrottler가 이번 프레임을 조용히 건너뛴다.
    private static func encodePreviewJPEG(_ buffer: CVPixelBuffer, ciContext: CIContext) -> Data? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let longSide = max(width, height)
        let maxSide = 640
        let scale = min(1.0, Double(maxSide) / Double(longSide))
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let scaled = scale < 1.0 ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ciImage
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.7]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
