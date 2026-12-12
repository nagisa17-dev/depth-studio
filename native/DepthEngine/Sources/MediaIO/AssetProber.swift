// 입력 자산 사전 조사 — duration/크기/preferredTransform/PAR/HDR/코덱 (architecture.md §1)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import IPCProtocol

/// `CGAffineTransform`의 Codable 래퍼 — probe 결과를 JSON으로 내보내면서도 Preprocess가 실제 행렬을
/// 그대로 쓸 수 있게 한다 (회전도만 저장하면 CIImage.transformed(by:)에 필요한 정보가 소실된다).
public struct CodableAffineTransform: Codable, Equatable, Sendable {
    public let a: Double
    public let b: Double
    public let c: Double
    public let d: Double
    public let tx: Double
    public let ty: Double

    public init(_ transform: CGAffineTransform) {
        a = Double(transform.a)
        b = Double(transform.b)
        c = Double(transform.c)
        d = Double(transform.d)
        tx = Double(transform.tx)
        ty = Double(transform.ty)
    }

    public var cgAffineTransform: CGAffineTransform {
        CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d), tx: CGFloat(tx), ty: CGFloat(ty))
    }
}

/// 입력 자산 조사 결과. `rotationDegrees`/`displayWidth`/`displayHeight`는 preferredTransform 적용 후
/// 사용자가 실제로 보는 방향/크기다 (naturalWidth/Height는 회전 전 raw 값).
public struct AssetProbeResult: Codable, Equatable, Sendable {
    public let durationSeconds: Double
    public let naturalWidth: Int
    public let naturalHeight: Int
    public let preferredTransform: CodableAffineTransform
    public let rotationDegrees: Int
    public let displayWidth: Int
    public let displayHeight: Int
    public let pixelAspectRatio: Double
    public let isHDR: Bool
    public let colorPrimaries: String?
    public let transferFunction: String?
    public let codecFourCC: String
    /// 표시용 참고값 — 샘플러 로직에는 절대 사용하지 않는다 (architecture.md §1: "로직 사용 금지").
    public let nominalFrameRate: Double
}

public struct AssetProber {
    public init() {}

    /// PAR≠1:1(비정방 픽셀) → `.unsupportedPar`, 비디오 트랙 없음/duration 0 → `.noVideoTrack`.
    public func probe(url: URL) async throws -> AssetProbeResult {
        let asset = AVURLAsset(url: url)

        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)

        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first, durationSeconds > 0, duration.isValid else {
            throw EngineError(
                code: .noVideoTrack,
                messageKo: "입력 파일에서 비디오 트랙을 찾을 수 없거나 길이가 0입니다.",
                recovery: "다른 파일을 선택하세요."
            )
        }

        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        let formatDescriptions = try await track.load(.formatDescriptions)

        let rotationDegrees = Self.rotationDegrees(from: transform)
        let swapped = rotationDegrees == 90 || rotationDegrees == 270
        let naturalWidth = Int(naturalSize.width.rounded())
        let naturalHeight = Int(naturalSize.height.rounded())
        let displayWidth = swapped ? naturalHeight : naturalWidth
        let displayHeight = swapped ? naturalWidth : naturalHeight

        guard let formatDescription = formatDescriptions.first else {
            throw EngineError(
                code: .noVideoTrack,
                messageKo: "비디오 트랙의 포맷 정보를 읽을 수 없습니다.",
                recovery: "다른 파일을 선택하세요."
            )
        }

        let codecFourCC = Self.fourCCString(CMFormatDescriptionGetMediaSubType(formatDescription))
        let pixelAspectRatio = Self.pixelAspectRatio(from: formatDescription)
        let (colorPrimaries, transferFunction) = Self.colorInfo(from: formatDescription)
        let isHDR = Self.isHDR(colorPrimaries: colorPrimaries, transferFunction: transferFunction)

        // 코덱 디코딩 가능성 사전 확인 — AVAssetReader+TrackOutput "생성"만 시도한다(startReading은
        // 호출하지 않아 저비용). 컨테이너 데뮤싱은 되지만 실제 디코더가 없는 코덱은 여기서 잡힌다 —
        // 그렇지 않으면 실제 처리 단계(FrameReader)에서야 뒤늦게 발견된다 (리뷰 A9).
        let probeOutputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        let probeTrackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: probeOutputSettings)
        guard let probeReader = try? AVAssetReader(asset: asset), probeReader.canAdd(probeTrackOutput) else {
            throw EngineError(
                code: .unsupportedCodec,
                messageKo: "지원하지 않는 코덱입니다 (코덱: \(codecFourCC)).",
                recovery: "H.264 등 지원 코덱으로 트랜스코딩한 뒤 다시 시도하세요."
            )
        }

        // 비정방 픽셀(anamorphic)은 MVP 명시 거부 (synthesis A9).
        guard abs(pixelAspectRatio - 1.0) < 0.001 else {
            throw EngineError(
                code: .unsupportedPar,
                messageKo: "비정방 픽셀 종횡비(PAR \(pixelAspectRatio))는 지원하지 않습니다.",
                recovery: "정방 픽셀(PAR 1:1)로 트랜스코딩한 뒤 다시 시도하세요."
            )
        }

        return AssetProbeResult(
            durationSeconds: durationSeconds,
            naturalWidth: naturalWidth,
            naturalHeight: naturalHeight,
            preferredTransform: CodableAffineTransform(transform),
            rotationDegrees: rotationDegrees,
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            pixelAspectRatio: pixelAspectRatio,
            isHDR: isHDR,
            colorPrimaries: colorPrimaries,
            transferFunction: transferFunction,
            codecFourCC: codecFourCC,
            nominalFrameRate: Double(nominalFrameRate)
        )
    }

    /// preferredTransform에서 회전각을 구해 가장 가까운 90도 배수로 스냅한다(부동소수 오차 방지).
    static func rotationDegrees(from transform: CGAffineTransform) -> Int {
        let radians = atan2(Double(transform.b), Double(transform.a))
        let degrees = radians * 180.0 / .pi
        let snapped = (Int((degrees / 90.0).rounded()) * 90) % 360
        return snapped < 0 ? snapped + 360 : snapped
    }

    /// PAR 확장(kCMFormatDescriptionExtension_PixelAspectRatio)이 없으면 정방 픽셀(1:1)로 간주한다 —
    /// 실측(2026-07-19): 이 프로젝트 픽스처는 물론 대부분의 디지털 네이티브 영상에 이 확장이 없다.
    static func pixelAspectRatio(from formatDescription: CMFormatDescription) -> Double {
        guard
            let ext = CMFormatDescriptionGetExtension(
                formatDescription,
                extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio
            ) as? [CFString: Any],
            let hSpacing = ext[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber,
            let vSpacing = ext[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber,
            vSpacing.doubleValue != 0
        else {
            return 1.0
        }
        return hSpacing.doubleValue / vSpacing.doubleValue
    }

    static func colorInfo(from formatDescription: CMFormatDescription) -> (primaries: String?, transfer: String?) {
        let primaries = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
        ) as? String
        let transfer = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) as? String
        return (primaries, transfer)
    }

    /// HDR 검출: transfer가 PQ/HLG 이거나 primaries가 BT.2020이면 HDR로 판정한다 (architecture.md §1).
    static func isHDR(colorPrimaries: String?, transferFunction: String?) -> Bool {
        if let transferFunction,
           transferFunction == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
               || transferFunction == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) {
            return true
        }
        if let colorPrimaries, colorPrimaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String) {
            return true
        }
        return false
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff), UInt8((code >> 8) & 0xff), UInt8(code & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}
