// 출력 영상 PTS 검증기 — 디코딩 없이 샘플 PTS만 읽어 CFR/무결성 판정 (L-003: decode-order 인지, 리뷰 A6:
// edit-list 인지 + 외부 기대 프레임수)
import Foundation
import AVFoundation
import CoreMedia

public struct ValidationReport: Codable, Equatable {
    public let frameCount: Int
    /// 아래 PTS 값들은 모두 **presentation 시간**이다 — track segment의 timeMapping으로 media PTS를
    /// 보정한 값(리뷰 A6). 예: H.264 인코더가 media PTS를 +2/30 밀고 보정용 edit list를 함께 쓰는 경우,
    /// raw media PTS를 그대로 읽으면 firstPTS가 0이 아닌 것처럼 보이지만 실제 presentation 시작은 0이다.
    public let firstPTSSeconds: Double
    public let lastPTSSeconds: Double
    public let durationSeconds: Double
    /// 정렬된 PTS의 연속 delta 중 고유값 집합 (허용오차 1/600s로 군집화), 오름차순 정렬.
    public let uniqueDeltasSeconds: [Double]
    /// 정렬 후 모든 인접 PTS가 엄격히 증가하는지 (중복 없음).
    public let monotonicAfterSort: Bool
    /// 정렬된 presentation PTS[k]가 CMTime(k, expectedFps)와 1/1200s 이내로 정확히 일치하는지(전 구간).
    /// frameCount==1이면 델타/슬롯 위반 대상이 없으므로 자명하게 true (리뷰 A6 — 이전엔 1프레임 출력이
    /// "CFR 아님"으로 오판되어 자기 자신을 삭제하는 버그가 있었다).
    public let isCFR: Bool
    public let expectedFps: Int
    /// 정렬된 presentation PTS[0]가 CMTime.zero와 정확히(허용오차 없이) 일치하는지.
    public let firstPTSExactZero: Bool
    /// |frameCount - expectedFrameCount| <= 1. expectedFrameCount는 SOURCE duration에서 유도된 값을
    /// 호출부가 넘긴다(자기참조 방지) — 넘기지 않으면 이 파일 자신의 probe duration으로 폴백한다.
    public let expectedFrameCountOK: Bool
    public let expectedFrameCount: Int
    /// F15: PTS 분석만으로는 잡지 못하는 컨테이너 구조 손상(예: 손상된 moov/샘플 테이블, 코덱 기술자 누락)을
    /// AVFoundation 자체의 재생 가능 판정으로 보강한다 — AVAssetReader가 샘플을 읽어낼 수 있다는 것과
    /// "실제 플레이어가 재생 가능하다고 보는가"는 서로 다른 불변식이다.
    public let isPlayable: Bool

    public init(
        frameCount: Int,
        firstPTSSeconds: Double,
        lastPTSSeconds: Double,
        durationSeconds: Double,
        uniqueDeltasSeconds: [Double],
        monotonicAfterSort: Bool,
        isCFR: Bool,
        expectedFps: Int,
        firstPTSExactZero: Bool,
        expectedFrameCountOK: Bool,
        expectedFrameCount: Int,
        isPlayable: Bool
    ) {
        self.frameCount = frameCount
        self.firstPTSSeconds = firstPTSSeconds
        self.lastPTSSeconds = lastPTSSeconds
        self.durationSeconds = durationSeconds
        self.uniqueDeltasSeconds = uniqueDeltasSeconds
        self.monotonicAfterSort = monotonicAfterSort
        self.isCFR = isCFR
        self.expectedFps = expectedFps
        self.firstPTSExactZero = firstPTSExactZero
        self.expectedFrameCountOK = expectedFrameCountOK
        self.expectedFrameCount = expectedFrameCount
        self.isPlayable = isPlayable
    }
}

public enum OutputValidatorError: Error, CustomStringConvertible {
    case noVideoTrack
    case cannotAddOutput
    case startReadingFailed(String)
    case readFailed(String)

    public var description: String {
        switch self {
        case .noVideoTrack: return "비디오 트랙 없음"
        case .cannotAddOutput: return "AVAssetReader에 트랙 출력을 추가할 수 없음"
        case .startReadingFailed(let reason): return "startReading 실패: \(reason)"
        case .readFailed(let reason): return "샘플 읽기 실패: \(reason)"
        }
    }
}

public struct OutputValidator {
    /// 정렬된 delta를 같은 값으로 묶는 허용오차 (초). 1/600s.
    private static let clusterToleranceSeconds = 1.0 / 600.0
    /// CFR 판정 시 delta/슬롯 정렬이 1/fps와 같다고 볼 허용오차 (초). 1/1200s.
    private static let cfrToleranceSeconds = 1.0 / 1200.0

    public init() {}

    /// 비디오 트랙 샘플 PTS를 outputSettings:nil로 (디코딩 없이) 수집한다.
    /// 압축 트랙 직독은 decode order이므로 반드시 presentation 순서로 정렬 후 판정한다 (L-003).
    /// - Parameter expectedFrameCount: SOURCE duration에서 유도된 기대 프레임수(자기참조 방지, 리뷰 A6).
    ///   nil이면 이 파일 자신의 probe duration으로 폴백한다(예: output-verify CLI를 소스 없이 단독으로
    ///   쓰는 경우).
    public func validateCFR(url: URL, expectedFps: Int, expectedFrameCount: Int? = nil) async throws -> ValidationReport {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw OutputValidatorError.noVideoTrack
        }

        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        // F15: PTS 기반 무결성 판정과 별개로, AVFoundation 자체가 이 asset을 재생 가능하다고 보는지 확인한다.
        let isPlayable = try await asset.load(.isPlayable)

        // edit list 보정 오프셋: (첫 non-empty segment의) source.start - target.start를 raw media PTS에서
        // 빼면 presentation 시간이 된다. segment가 없으면(대부분의 non-edit-list 파일) 오프셋 0(항등).
        let segments = try await track.load(.segments)
        let presentationOffset: CMTime
        if let firstNonEmpty = segments.first(where: { !$0.isEmpty }) {
            presentationOffset = CMTimeSubtract(firstNonEmpty.timeMapping.source.start, firstNonEmpty.timeMapping.target.start)
        } else {
            presentationOffset = .zero
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw OutputValidatorError.cannotAddOutput
        }
        reader.add(output)

        guard reader.startReading() else {
            throw OutputValidatorError.startReadingFailed(reader.error?.localizedDescription ?? "알 수 없는 오류")
        }

        var ptsList: [CMTime] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            // AVAssetReaderTrackOutput은 실제 프레임 데이터가 없는 빈 마커 CMSampleBuffer(numSamples==0)를
            // 트랙 시작/끝 부근에서 함께 내보낼 수 있다 (실측: cfr30 30프레임 파일에서 4개 혼입, PTS가 nan이거나
            // 인접 실프레임과 중복). 실제 프레임이 아니므로 numSamples>0인 것만 채택한다.
            guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { continue }
            let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard rawPTS.isValid else { continue }
            ptsList.append(CMTimeSubtract(rawPTS, presentationOffset)) // media PTS → presentation PTS.
        }

        if reader.status == .failed {
            throw OutputValidatorError.readFailed(reader.error?.localizedDescription ?? "알 수 없는 오류")
        }

        // decode order로 들어왔을 수 있으므로 presentation 순서로 재정렬한다 (L-003).
        ptsList.sort { CMTimeCompare($0, $1) < 0 }

        let frameCount = ptsList.count
        let firstPTS = ptsList.first ?? .zero
        let lastPTS = ptsList.last ?? .zero
        let firstPTSExactZero = frameCount > 0 && CMTimeCompare(firstPTS, .zero) == 0

        var monotonic = true
        var deltas: [Double] = []
        if frameCount > 1 {
            for i in 1..<frameCount {
                if CMTimeCompare(ptsList[i], ptsList[i - 1]) <= 0 {
                    monotonic = false
                }
                let deltaSeconds = CMTimeGetSeconds(ptsList[i]) - CMTimeGetSeconds(ptsList[i - 1])
                if !deltas.contains(where: { abs($0 - deltaSeconds) <= Self.clusterToleranceSeconds }) {
                    deltas.append(deltaSeconds)
                }
            }
        }
        deltas.sort()

        // 슬롯 정렬 판정: 정렬된 presentation PTS[k]가 CMTime(k, expectedFps)와 1/1200s 이내인지 전 구간
        // 확인한다 — 델타 균일성만으로는 "전체가 일정 오프셋만큼 밀린" 경우를 잡아내지 못한다(edit-list
        // 보정을 놓치면 바로 이 형태로 나타난다). frameCount==1은 위반할 슬롯 관계 자체가 없으므로 자명한
        // CFR로 취급한다(리뷰 A6 — 이전 버전의 "sub-0.05s 자기 삭제" 버그 수정).
        let isCFRResult: Bool
        if frameCount == 1 {
            isCFRResult = true
        } else if frameCount == 0 {
            isCFRResult = false
        } else {
            isCFRResult = (0..<frameCount).allSatisfy { k in
                let target = CMTime(value: Int64(k), timescale: Int32(expectedFps))
                let diffSeconds = abs(CMTimeGetSeconds(CMTimeSubtract(ptsList[k], target)))
                return diffSeconds <= Self.cfrToleranceSeconds
            }
        }

        let effectiveExpectedCount = expectedFrameCount ?? Int((durationSeconds * Double(expectedFps)).rounded())
        let frameCountOK = abs(frameCount - effectiveExpectedCount) <= 1

        return ValidationReport(
            frameCount: frameCount,
            firstPTSSeconds: CMTimeGetSeconds(firstPTS),
            lastPTSSeconds: CMTimeGetSeconds(lastPTS),
            durationSeconds: durationSeconds,
            uniqueDeltasSeconds: deltas,
            monotonicAfterSort: monotonic,
            isCFR: isCFRResult,
            expectedFps: expectedFps,
            firstPTSExactZero: firstPTSExactZero,
            expectedFrameCountOK: frameCountOK,
            expectedFrameCount: effectiveExpectedCount,
            isPlayable: isPlayable
        )
    }
}
