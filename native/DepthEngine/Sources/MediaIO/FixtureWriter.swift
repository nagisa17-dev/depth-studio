// 합성 테스트 영상(fixture) 생성기 — H.264/MP4, 정수 CMTime PTS 산술만 사용 (L-003)
import Foundation
import AVFoundation
import CoreVideo

public enum FixtureWriterError: Error, CustomStringConvertible {
    case cannotAddInput
    case startWritingFailed(String)
    case pixelBufferPoolUnavailable
    case pixelBufferCreationFailed(Int32)
    case appendFailed(frameIndex: Int, underlying: String)
    case finishFailed(String)

    public var description: String {
        switch self {
        case .cannotAddInput:
            return "AVAssetWriter에 input을 추가할 수 없음"
        case .startWritingFailed(let reason):
            return "startWriting 실패: \(reason)"
        case .pixelBufferPoolUnavailable:
            return "adaptor.pixelBufferPool 사용 불가"
        case .pixelBufferCreationFailed(let status):
            return "CVPixelBuffer 생성 실패 (CVReturn=\(status))"
        case .appendFailed(let frameIndex, let underlying):
            return "append 실패 (frame \(frameIndex)): \(underlying)"
        case .finishFailed(let reason):
            return "finishWriting 실패: \(reason)"
        }
    }
}

public final class FixtureWriter {
    public init() {}

    /// 프로파일에 따라 fixture MP4 파일을 생성하고 실제로 기록한 프레임 수를 반환한다.
    @discardableResult
    public func write(profile: FixtureProfile, durationSeconds: Double = 5, to url: URL) throws -> Int {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: profile.width,
            AVVideoHeightKey: profile.height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600
        input.transform = profile.transform

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: profile.width,
            kCVPixelBufferHeightKey as String: profile.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )

        guard writer.canAdd(input) else {
            throw FixtureWriterError.cannotAddInput
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw FixtureWriterError.startWritingFailed(writer.error?.localizedDescription ?? "알 수 없는 오류")
        }
        writer.startSession(atSourceTime: .zero)

        let frameCount = profile.frameCount(forDurationSeconds: durationSeconds)
        let fps = profile.nominalFps
        let sceneCutEverySeconds = profile.sceneCutEverySeconds

        var accumulatedTicks: Int64 = 0
        var frameIndex = 0
        var writeError: FixtureWriterError?

        let queue = DispatchQueue(label: "depth-studio.fixture-writer.\(profile.name)")
        let doneSemaphore = DispatchSemaphore(value: 0)

        input.requestMediaDataWhenReady(on: queue) {
            // isReadyForMoreMediaData 폴링 루프 — 준비된 동안만 append하고, 소진되면 콜백이 다시 불릴 때까지 반환한다.
            while input.isReadyForMoreMediaData {
                if frameIndex >= frameCount {
                    input.markAsFinished()
                    doneSemaphore.signal()
                    return
                }

                guard let pool = adaptor.pixelBufferPool else {
                    writeError = .pixelBufferPoolUnavailable
                    input.markAsFinished()
                    doneSemaphore.signal()
                    return
                }

                var pixelBufferOut: CVPixelBuffer?
                let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
                guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
                    writeError = .pixelBufferCreationFailed(status)
                    input.markAsFinished()
                    doneSemaphore.signal()
                    return
                }

                if profile.usesCornerMarkers {
                    FixtureRenderer.renderCornerMarkers(into: pixelBuffer, width: profile.width, height: profile.height)
                } else {
                    FixtureRenderer.render(
                        into: pixelBuffer,
                        frameIndex: frameIndex,
                        width: profile.width,
                        height: profile.height,
                        fps: fps,
                        sceneCutEverySeconds: sceneCutEverySeconds
                    )
                }

                // PTS는 정수 tick 누적으로만 계산한다 (L-003) — Double 누적 금지.
                let pts = CMTime(value: accumulatedTicks, timescale: profile.timescale)
                let appended = adaptor.append(pixelBuffer, withPresentationTime: pts)
                guard appended else {
                    writeError = .appendFailed(
                        frameIndex: frameIndex,
                        underlying: writer.error?.localizedDescription ?? "알 수 없는 오류"
                    )
                    input.markAsFinished()
                    doneSemaphore.signal()
                    return
                }

                accumulatedTicks += profile.durationTicks(frameIndex)
                frameIndex += 1
            }
        }

        doneSemaphore.wait()

        if let writeError {
            writer.cancelWriting()
            throw writeError
        }

        // 정확한 누적 총 duration에서 세션을 종료한다 (정수 tick 그대로 사용).
        let endTime = CMTime(value: accumulatedTicks, timescale: profile.timescale)
        writer.endSession(atSourceTime: endTime)

        let finishSemaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finishSemaphore.signal()
        }
        finishSemaphore.wait()

        guard writer.status == .completed else {
            throw FixtureWriterError.finishFailed(
                writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)"
            )
        }

        return frameIndex
    }
}
