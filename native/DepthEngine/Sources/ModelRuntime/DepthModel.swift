// Core ML 뎁스 모델 로드/warm-up/동기 추론 — modelDescription 기준 입출력 이름 해석 (architecture.md §5)
import CoreML
import CoreVideo
import Foundation
import IPCProtocol

/// CLI `--compute-units` 값 → `MLComputeUnits` 매핑. 매핑 로직을 ModelRuntime 내부로 캡슐화해
/// 상위 레이어(DepthPipeline/CLI)가 CoreML 타입을 직접 다루지 않게 한다.
public enum ComputeUnitsOption: String, Codable, CaseIterable, Sendable {
    case all
    case ane
    case gpu
    case cpu

    var mlComputeUnits: MLComputeUnits {
        switch self {
        case .all: return .all
        case .ane: return .cpuAndNeuralEngine
        case .gpu: return .cpuAndGPU
        case .cpu: return .cpuOnly
        }
    }
}

/// Depth Anything V2 Small(Core ML) 모델 래퍼. 인스턴스 1개, 동기 `predict` 직렬 호출 (Phase 1).
public final class DepthModel {
    public let inputFeatureName: String
    public let outputFeatureName: String
    public let inputWidth: Int
    public let inputHeight: Int
    private let model: MLModel
    private var didAssertOutputFormat = false

    /// 실측 확정값(L-002): Core ML 출력 "Image(Color)" 표기는 실제 포맷이 아니다 — 실행 결과 버퍼의
    /// fourcc가 진실이다. 첫 prediction에서 이 값과 일치하는지 어설션한다.
    private static let expectedOutputPixelFormat = kCVPixelFormatType_OneComponent16Half

    public init(modelURL: URL, computeUnits: ComputeUnitsOption) throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw EngineError(
                code: .modelMissing,
                messageKo: "모델 파일이 없습니다: \(modelURL.path)",
                // F14: 패키징된 사용자는 scripts/를 실행할 수 없다(저장소가 없음) — 재설치 안내를 먼저 주고,
                // 개발 환경 대체 경로는 괄호로 병기한다.
                recovery: "모델 파일이 없거나 손상되었습니다. 앱을 다시 설치하세요. (개발 환경: scripts/fetch-model.sh + build-native.sh)"
            )
        }

        let config = MLModelConfiguration()
        config.computeUnits = computeUnits.mlComputeUnits

        let model: MLModel
        do {
            model = try MLModel(contentsOf: modelURL, configuration: config)
        } catch {
            throw EngineError(
                code: .modelLoadFailed,
                messageKo: "모델 로드 실패: \(error.localizedDescription)",
                recovery: "모델 파일이 없거나 손상되었습니다. 앱을 다시 설치하세요. (개발 환경: scripts/fetch-model.sh + build-native.sh)"
            )
        }

        // 입출력 이름/shape/포맷은 하드코딩하지 않고 modelDescription에서 런타임으로 읽는다
        // (프로젝트 CLAUDE.md: "모델 I/O 하드코딩 금지").
        let description = model.modelDescription
        guard
            let inputEntry = description.inputDescriptionsByName.first(where: { $0.value.type == .image }),
            let inputConstraint = inputEntry.value.imageConstraint
        else {
            throw EngineError(
                code: .modelLoadFailed,
                messageKo: "모델에서 이미지 입력 feature를 찾을 수 없습니다.",
                recovery: "모델 파일을 확인하세요."
            )
        }
        guard let outputEntry = description.outputDescriptionsByName.first(where: { $0.value.type == .image }) else {
            throw EngineError(
                code: .modelLoadFailed,
                messageKo: "모델에서 이미지 출력 feature를 찾을 수 없습니다.",
                recovery: "모델 파일을 확인하세요."
            )
        }

        self.model = model
        self.inputFeatureName = inputEntry.key
        self.outputFeatureName = outputEntry.key
        self.inputWidth = inputConstraint.pixelsWide
        self.inputHeight = inputConstraint.pixelsHigh

        // 로드 직후 dummy BGRA 버퍼로 warm-up 1회 (architecture.md §5) — 벤치 지표(고유 추론 지연)에서 제외된다.
        try warmUp()
    }

    /// 동기 단일 프레임 추론. 첫 호출에서 출력 CVPixelBuffer의 fourcc가 L00h인지 어설션한다 (L-002).
    public func predict(pixelBuffer: CVPixelBuffer) throws -> CVPixelBuffer {
        let featureValue = MLFeatureValue(pixelBuffer: pixelBuffer)
        let provider: MLDictionaryFeatureProvider
        do {
            provider = try MLDictionaryFeatureProvider(dictionary: [inputFeatureName: featureValue])
        } catch {
            throw EngineError(
                code: .inferenceFailed,
                messageKo: "입력 feature provider 생성 실패: \(error)",
                recovery: "다시 시도하세요."
            )
        }

        let result: MLFeatureProvider
        do {
            result = try model.prediction(from: provider)
        } catch {
            throw EngineError(
                code: .inferenceFailed,
                messageKo: "추론 실패: \(error.localizedDescription)",
                recovery: "computeUnits 설정을 변경해 다시 시도하세요."
            )
        }

        guard
            let outputFeature = result.featureValue(for: outputFeatureName),
            let outputBuffer = outputFeature.imageBufferValue
        else {
            throw EngineError(
                code: .modelOutputFormatUnexpected,
                messageKo: "모델 출력에서 이미지 버퍼를 얻지 못했습니다.",
                recovery: "모델 파일을 확인하세요."
            )
        }

        if !didAssertOutputFormat {
            let actualFormat = CVPixelBufferGetPixelFormatType(outputBuffer)
            guard actualFormat == Self.expectedOutputPixelFormat else {
                throw EngineError(
                    code: .modelOutputFormatUnexpected,
                    messageKo: "모델 출력 포맷이 예상과 다릅니다 (실제=\(actualFormat), 기대=OneComponent16Half/L00h).",
                    recovery: "모델 버전을 확인하세요."
                )
            }
            didAssertOutputFormat = true
        }

        return outputBuffer
    }

    private func warmUp() throws {
        guard let dummy = Self.makeDummyBGRABuffer(width: inputWidth, height: inputHeight) else {
            throw EngineError(
                code: .modelLoadFailed,
                messageKo: "warm-up용 더미 버퍼 생성 실패",
                recovery: "다시 시도하세요."
            )
        }
        _ = try predict(pixelBuffer: dummy)
    }

    private static func makeDummyBGRABuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBufferOut
        )
        guard status == kCVReturnSuccess, let buffer = pixelBufferOut else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
