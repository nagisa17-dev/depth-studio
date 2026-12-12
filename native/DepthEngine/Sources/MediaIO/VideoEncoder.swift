// 출력 비디오 인코더 — H.264 + BT.709, adaptor pool 전용, append 후 불변 규율 (architecture.md §7)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import IPCProtocol

/// `AVAssetWriter` + `AVAssetWriterInputPixelBufferAdaptor` 래퍼.
/// - 출력 버퍼는 `makeOutputPixelBuffer()`(adaptor pool)에서만 얻는다.
/// - **append 후 그 버퍼에 재기록 금지** — 복제 프레임은 `appendDuplicateFrame`으로 동일 버퍼를 재사용한다.
/// - `<out>.partial-<uuid8>.mp4`에 기록 후 `finish()`에서 검증→`rename(2)` 원자적 교체 (리뷰 A3).
public final class VideoEncoder {
    public let width: Int
    public let height: Int
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let partialURL: URL
    private let finalURL: URL
    private let cancellationToken: CancellationToken?
    /// 벤치 진단용 — adaptor pool에서 새 버퍼를 실제로 몇 번 획득했는지 (architecture.md §8, 리뷰 A12로 개명).
    public private(set) var poolAcquisitionCount = 0
    /// 리뷰 A12 — makeOutputPixelBuffer()가 vend한 버퍼의 서로 다른 주소를 최대 64개까지 추적해 pool의
    /// 실질 순환 크기를 근사한다(진단 지표 — DepthPostProcessor.distinctBuffersSeen과 동일 설계 의도).
    private var distinctBufferIdentifiers: Set<ObjectIdentifier> = []
    private static let distinctBuffersCap = 64
    public var distinctBuffersSeen: Int { distinctBufferIdentifiers.count }
    /// append 대기 무진행(no-progress) 타임아웃(초) — writer가 이 시간 동안 준비되지 않으면 포기한다
    /// (리뷰 A2: "writer-failure spin" 방지). public인 이유는 테스트가 상수를 직접 참조할 수 있게 하기 위함.
    public static let appendWaitTimeoutSeconds: Double = 30.0

    /// 디버그/릴리즈 공통(release-active) append 규율 가드 — 직전에 append된 바로 그 버퍼만 추적한다
    /// (히스토리 전체가 아님). `CVPixelBufferPool`은 해제된 버퍼의 IOSurface/메모리를 재사용하므로, 과거에
    /// append된 모든 버퍼의 `ObjectIdentifier`를 영구히 쌓아두면 오래전 버퍼가 deinit된 뒤 그 주소가 새로
    /// vend된 버퍼에 재사용될 때 거짓 양성이 발생한다(L-006, 실측: frame 7에서 재현). 이 프로퍼티가 버퍼를
    /// 강하게 참조하는 동안은 그 주소가 재사용될 수 없으므로 "직전 1개만 비교"가 안전하다.
    /// 리뷰 A11: 예전에는 `#if DEBUG precondition`으로 릴리즈 빌드에서 검사 자체가 사라졌다 — 포인터
    /// 비교 1회는 프레임당 비용이 사실상 0이므로 릴리즈에서도 항상 켜두고, 위반 시 크래시 대신
    /// `EngineError(.internalInvariant)`를 구조화 보고한다.
    private var lastAppendedBuffer: CVPixelBuffer?

    /// - Parameter estimatedOutputBytes: 사전 디스크 공간 확인용 대략적 예상 크기(과대추정 지향 — root §12 fail-closed).
    /// - Parameter cancellationToken: append 대기 루프에서 취소 여부를 확인한다(리뷰 A4). nil이면 취소 불가.
    public init(
        outputURL: URL,
        width: Int,
        height: Int,
        fps: Int32 = 30,
        estimatedOutputBytes: Int64,
        cancellationToken: CancellationToken? = nil
    ) throws {
        self.width = width
        self.height = height
        self.finalURL = outputURL
        self.cancellationToken = cancellationToken
        // 동시에 같은 출력 경로를 노리는 다른 job과 partial 파일 이름이 충돌하지 않도록 호출마다 고유한
        // uuid8 접미사를 붙인다(리뷰 A3). 다른 job이 소유할 수 있는 기존 `*.partial-*.mp4`는 절대 건드리지
        // 않는다 — 아래 stale-cleanup은 "이 인스턴스의 partialURL"과 정확히 같은 경로일 때만 동작한다.
        let uuid8 = String(UUID().uuidString.prefix(8)).lowercased()
        self.partialURL = URL(fileURLWithPath: outputURL.path + ".partial-\(uuid8).mp4")

        try Self.checkDiskSpace(outputURL: outputURL, estimatedBytes: estimatedOutputBytes)

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: partialURL.path) {
            // uuid8 충돌은 사실상 불가능에 가깝지만, 만에 하나 이 정확한 경로에 잔존 파일이 있다면(예:
            // 비정상 종료 잔재) 우리 자신의 partial 경로이므로 정리한다 — 다른 job 소유 파일은 아니다.
            try? FileManager.default.removeItem(at: partialURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: partialURL, fileType: .mp4)
        } catch {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "인코더 초기화 실패: \(error.localizedDescription)",
                recovery: "출력 경로 권한을 확인하세요."
            )
        }

        // BT.709 색공간 명시 태그 (synthesis A5).
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: colorProperties
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )

        guard writer.canAdd(input) else {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "writer에 비디오 input을 추가할 수 없습니다.",
                recovery: "다시 시도하세요."
            )
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "인코딩 시작 실패: \(writer.error?.localizedDescription ?? "알 수 없는 오류")",
                recovery: "출력 경로 권한/디스크 공간을 확인하세요."
            )
        }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }

    /// 이 인코더가 기록 중인 partial 파일의 전체 경로 — 진단/테스트용(리뷰 A3 충돌 회피 검증).
    public var partialFilePath: String { partialURL.path }

    /// adaptor pool에서 새 출력 버퍼를 얻는다 — **고유(추론) 프레임 전용**. startSession 이후에만 유효.
    public func makeOutputPixelBuffer() throws -> CVPixelBuffer {
        guard let pool = adaptor.pixelBufferPool else {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "adaptor pixelBufferPool을 사용할 수 없습니다.",
                recovery: "다시 시도하세요."
            )
        }
        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "출력 픽셀버퍼 생성 실패 (CVReturn=\(status)).",
                recovery: "메모리 상태를 확인하세요."
            )
        }
        poolAcquisitionCount += 1
        if distinctBufferIdentifiers.count < Self.distinctBuffersCap {
            distinctBufferIdentifiers.insert(ObjectIdentifier(pixelBuffer))
        }
        return pixelBuffer
    }

    /// 고유(새로 추론된) 프레임 append — 반드시 `makeOutputPixelBuffer()`로 갓 얻어 채운 버퍼여야 한다.
    public func appendUniqueFrame(_ buffer: CVPixelBuffer, presentationTime: CMTime, frameIndex: Int) throws {
        guard buffer !== lastAppendedBuffer else {
            throw EngineError(
                code: .internalInvariant,
                messageKo: "append 후 불변 규율 위반: 직전에 append된 바로 그 버퍼가 새(고유) 프레임으로 재사용되었습니다.",
                recovery: "버그 리포트를 남기고 다시 시도하세요.",
                frameIndex: frameIndex
            )
        }
        try appendInternal(buffer, presentationTime: presentationTime, frameIndex: frameIndex)
        lastAppendedBuffer = buffer
    }

    /// 복제 프레임 append — 직전에 append된 바로 그 불변 버퍼를 새 PTS로만 재사용해야 한다(재기록 금지).
    public func appendDuplicateFrame(_ buffer: CVPixelBuffer, presentationTime: CMTime, frameIndex: Int) throws {
        guard buffer === lastAppendedBuffer else {
            throw EngineError(
                code: .internalInvariant,
                messageKo: "복제 프레임은 직전에 append된 바로 그 불변 버퍼만 재사용해야 합니다.",
                recovery: "버그 리포트를 남기고 다시 시도하세요.",
                frameIndex: frameIndex
            )
        }
        try appendInternal(buffer, presentationTime: presentationTime, frameIndex: frameIndex)
    }

    private func appendInternal(_ buffer: CVPixelBuffer, presentationTime: CMTime, frameIndex: Int) throws {
        // Phase 1 단순형 게이트(폴링) — requestMediaDataWhenReady는 "콜백이 스스로 다음 프레임을 당겨가는"
        // pull-model이라, 이 프로젝트가 각 스테이지를 직렬로 push하는 구조(architecture.md §0)와 맞지
        // 않는다(Phase 2 오버랩 도입 시 재검토). 폴링은 유지하되, writer 실패/취소와 무진행(no-progress)
        // 타임아웃, 취소 토큰을 함께 감시한다 (리뷰 A2/A4).
        let waitStart = DispatchTime.now()
        while !input.isReadyForMoreMediaData {
            if let cancellationToken, cancellationToken.isCancelled {
                throw EngineError(
                    code: .cancelled,
                    messageKo: "사용자 요청으로 취소되었습니다.",
                    recovery: "다시 시작하세요.",
                    frameIndex: frameIndex,
                    pts: CMTimeGetSeconds(presentationTime)
                )
            }
            if writer.status == .failed || writer.status == .cancelled {
                throw EngineError(
                    code: .encodeFailed,
                    messageKo: "writer가 실패/취소 상태입니다: " +
                        "\(writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)")",
                    recovery: "다시 시도하세요.",
                    frameIndex: frameIndex,
                    pts: CMTimeGetSeconds(presentationTime)
                )
            }
            let elapsedSeconds = Double(DispatchTime.now().uptimeNanoseconds - waitStart.uptimeNanoseconds) / 1_000_000_000
            guard elapsedSeconds < Self.appendWaitTimeoutSeconds else {
                throw EngineError(
                    code: .encodeFailed,
                    messageKo: "writer가 \(Int(Self.appendWaitTimeoutSeconds))초 동안 준비되지 않아 시간 초과했습니다.",
                    recovery: "디스크 I/O 상태를 확인하고 다시 시도하세요.",
                    frameIndex: frameIndex,
                    pts: CMTimeGetSeconds(presentationTime)
                )
            }
            usleep(500)
        }
        let appended = adaptor.append(buffer, withPresentationTime: presentationTime)
        guard appended else {
            throw EngineError(
                code: .encodeFailed,
                messageKo: "프레임 append 실패: \(writer.error?.localizedDescription ?? "알 수 없는 오류")",
                recovery: "디스크 공간과 출력 경로 권한을 확인하세요.",
                frameIndex: frameIndex,
                pts: CMTimeGetSeconds(presentationTime)
            )
        }
    }

    /// 세션 종료 + finishWriting + 검증 + `rename(2)` 원자적 교체. 실패 시 partial 파일을 정리한다.
    /// - Parameter sourceDurationSeconds: 검증기에 넘길 기대 프레임수 산출 기준(SOURCE duration) — 출력
    ///   파일 자기 자신의 duration을 재는 자기참조 검증을 피한다 (리뷰 A6).
    /// - Parameter onPhaseChange: F7 — 진입 시 "finalizing"(endSession~finishWriting), 검증 시작 직전
    ///   "verifying"으로 호출된다. IPC 진행 이벤트로 실제 단계를 보고하는 데 쓴다.
    public func finish(
        outputFrameCount: Int,
        fps: Int32,
        sourceDurationSeconds: Double,
        onPhaseChange: ((String) -> Void)? = nil
    ) async throws {
        onPhaseChange?("finalizing")
        writer.endSession(atSourceTime: CMTime(value: Int64(outputFrameCount), timescale: fps))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }

        guard writer.status == .completed else {
            cleanupPartial()
            throw EngineError(
                code: .encodeFailed,
                messageKo: "인코딩 완료 실패: \(writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)")",
                recovery: "다시 시도하세요."
            )
        }

        onPhaseChange?("verifying")
        let expectedFrameCount = Int((sourceDurationSeconds * Double(fps)).rounded())
        let report: ValidationReport
        do {
            report = try await OutputValidator().validateCFR(
                url: partialURL, expectedFps: Int(fps), expectedFrameCount: expectedFrameCount
            )
        } catch {
            cleanupPartial()
            throw EngineError(
                code: .outputVerifyFailed,
                messageKo: "출력 파일 검증 중 오류: \(error)",
                recovery: "다시 인코딩하세요."
            )
        }
        // F15: PTS 무결성 4항목 + AVFoundation 자체의 재생 가능 판정(isPlayable)까지 전부 통과해야 완료로
        // 받아들인다 — PTS만 온전하고 컨테이너 구조(moov/샘플 테이블 등)가 손상된 파일을 완료로 오인하지 않는다.
        guard report.monotonicAfterSort, report.isCFR, report.expectedFrameCountOK, report.firstPTSExactZero, report.isPlayable else {
            cleanupPartial()
            throw EngineError(
                code: .outputVerifyFailed,
                messageKo: "출력 파일 검증 실패 (frameCount=\(report.frameCount), CFR=\(report.isCFR), " +
                    "monotonic=\(report.monotonicAfterSort), firstPTSExactZero=\(report.firstPTSExactZero), " +
                    "isPlayable=\(report.isPlayable)).",
                recovery: "다시 인코딩하세요."
            )
        }

        let renameResult = rename(partialURL.path, finalURL.path)
        guard renameResult == 0 else {
            let savedErrno = errno
            cleanupPartial()
            throw EngineError(
                code: .encodeFailed,
                messageKo: "최종 파일 rename 실패 (errno=\(savedErrno)).",
                recovery: "출력 경로 권한을 확인하세요."
            )
        }
    }

    /// 취소/실패 시 partial 삭제 (architecture.md §7).
    public func cancelAndCleanup() {
        writer.cancelWriting()
        cleanupPartial()
    }

    private func cleanupPartial() {
        try? FileManager.default.removeItem(at: partialURL)
    }

    /// `volumeAvailableCapacityForImportantUsage` < 예상 크기 → `.diskFull` 사전 오류.
    private static func checkDiskSpace(outputURL: URL, estimatedBytes: Int64) throws {
        var probeURL = outputURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: probeURL.path) {
            let parent = probeURL.deletingLastPathComponent()
            if parent.path == probeURL.path { break }
            probeURL = parent
        }
        guard
            let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
            let available = values.volumeAvailableCapacityForImportantUsage
        else {
            return // 용량을 알 수 없으면(네트워크 볼륨 등) 건너뛴다 — finishWriting/append 실패가 최종 방어선.
        }
        guard available >= estimatedBytes else {
            throw EngineError(
                code: .diskFull,
                messageKo: "디스크 여유 공간이 부족합니다 (가용 \(available) bytes < 예상 \(estimatedBytes) bytes).",
                recovery: "공간을 확보한 뒤 다시 시도하세요."
            )
        }
    }
}
