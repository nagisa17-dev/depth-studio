// 소스 비디오 프레임 순차 디코더 — BGRA IOSurface 직접 요청, PTS 첫 샘플 기준 rebase (architecture.md §2)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import IPCProtocol

/// `AVAssetReaderTrackOutput`을 감싸 BGRA `CVPixelBuffer` + rebase된 PTS 쌍을 순차로 내보낸다.
/// 매 프레임 seek 금지, 순차 읽기 전용 (architecture.md §2).
public final class FrameReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var basePTS: CMTime?
    private var consecutiveDecodeFailures = 0
    /// 연속 손상 샘플이 이 횟수에 도달하면 `.decodeFailed`를 던진다 (architecture.md §3).
    private static let maxConsecutiveDecodeFailures = 5

    public init(asset: AVURLAsset, track: AVAssetTrack) throws {
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false

        let reader = try AVAssetReader(asset: asset)
        guard reader.canAdd(output) else {
            throw EngineError(
                code: .decodeFailed,
                messageKo: "리더에 비디오 트랙 출력을 추가할 수 없습니다.",
                recovery: "파일 형식을 확인하세요."
            )
        }
        reader.add(output)

        guard reader.startReading() else {
            throw EngineError(
                code: .decodeFailed,
                messageKo: "디코딩 시작 실패: \(reader.error?.localizedDescription ?? "알 수 없는 오류")",
                recovery: "파일이 손상되지 않았는지 확인하세요."
            )
        }

        self.reader = reader
        self.output = output
    }

    /// 다음 소스 프레임을 반환한다. 스트림 끝이면 nil. PTS는 첫 유효 샘플 PTS를 0으로 하는 상대값이다
    /// (edit list/비영점 시작 대응, architecture.md §2).
    public func nextFrame() throws -> (pts: CMTime, pixelBuffer: CVPixelBuffer)? {
        while true {
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    throw EngineError(
                        code: .decodeFailed,
                        messageKo: "디코딩 중 오류: \(reader.error?.localizedDescription ?? "알 수 없는 오류")",
                        recovery: "파일이 손상되지 않았는지 확인하세요."
                    )
                }
                return nil
            }

            // 실제 프레임이 없는 빈 마커 샘플버퍼가 섞여 나올 수 있다 (L-005) — numSamples>0만 채택.
            guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { continue }

            let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard rawPTS.isValid, let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                consecutiveDecodeFailures += 1
                if consecutiveDecodeFailures >= Self.maxConsecutiveDecodeFailures {
                    throw EngineError(
                        code: .decodeFailed,
                        messageKo: "손상된 샘플이 연속 \(Self.maxConsecutiveDecodeFailures)회 발생했습니다.",
                        recovery: "파일이 손상되지 않았는지 확인하세요."
                    )
                }
                continue
            }
            consecutiveDecodeFailures = 0

            if basePTS == nil {
                basePTS = rawPTS
            }
            let rebasedPTS = CMTimeSubtract(rawPTS, basePTS!)
            return (rebasedPTS, imageBuffer)
        }
    }

    /// 취소 시 즉시 리딩을 중단한다 (리뷰 A4). 이후 `nextFrame()` 호출은 reader.status에 따라
    /// nil을 반환하거나 오류를 던질 수 있으므로, 호출부는 취소 직후 추가 `nextFrame()` 호출을
    /// 하지 않는 것을 전제로 한다(PipelineRunner는 취소 감지 즉시 루프를 빠져나간다).
    public func cancelReading() {
        reader.cancelReading()
    }
}
