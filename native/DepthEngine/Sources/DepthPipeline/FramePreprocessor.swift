// 입력 프레임 전처리 — preferredTransform 적용(+extent 원점 translate) 후 모델 입력 크기로 stretch
// (architecture.md §4. 표제가 "MediaIO/PostProcessing" 양쪽을 명시하므로, 두 스테이지를 실제로 잇는
// DepthPipeline 레이어에 내부 타입으로 둔다 — Preprocess는 PipelineRunner 외 다른 호출자가 없다.)
// public인 이유: A16 회전 콘텐츠 정확성 테스트가 이 스테이지를 직접 호출해 "결정적(deterministic) 기하
// 변환"만 검증한다 — 뎁스 모델 추론 이후의 최종 출력값은 모델의 의미적(semantic) 편향 때문에 코너별
// 정밀한 순위 비교에 신뢰할 수 없다는 것을 실측으로 확인했다(회전 여부와 무관하게 "프레임 상단이 더
// 밝다"는 위치 편향이 라벨 순서보다 강하게 나타남 — 회전이 실제로 깨져도 우연히 비슷한 패턴이 나올 수
// 있어 최종 출력만으로는 회전 정확성을 안정적으로 판별할 수 없다). 전처리 단계는 순수 기하 리샘플이라
// 결정적이므로 여기서 코너 대응을 검증하는 것이 더 신뢰할 수 있는 증거다.
import CoreImage
import CoreVideo
import Foundation
import IPCProtocol

public final class FramePreprocessor {
    public let modelInputWidth: Int
    public let modelInputHeight: Int
    private let pool: CVPixelBufferPool
    /// pool에서 새 버퍼를 실제로 획득한 횟수 (리뷰 A12: poolAllocationCount에서 개명).
    private(set) var poolAcquisitionCount = 0
    /// 리뷰 A12 — 본 서로 다른 버퍼 주소를 최대 64개까지 추적(진단 지표, DepthPostProcessor와 동일 설계).
    private var distinctBufferIdentifiers: Set<ObjectIdentifier> = []
    private static let distinctBuffersCap = 64
    var distinctBuffersSeen: Int { distinctBufferIdentifiers.count }

    public init(modelInputWidth: Int, modelInputHeight: Int) throws {
        self.modelInputWidth = modelInputWidth
        self.modelInputHeight = modelInputHeight

        let poolAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: modelInputWidth,
            kCVPixelBufferHeightKey as String: modelInputHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        var poolOut: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, poolAttrs as CFDictionary, &poolOut)
        guard status == kCVReturnSuccess, let created = poolOut else {
            throw EngineError(
                code: .decodeFailed,
                messageKo: "전처리용 픽셀버퍼 pool 생성 실패",
                recovery: "다시 시도하세요."
            )
        }
        self.pool = created
    }

    /// ①preferredTransform 적용 + extent 원점 translate → ②모델 입력 크기로 stretch → ③IOSurface pool
    /// 버퍼로 렌더링 (architecture.md §4). CIContext는 상위(PipelineRunner)에서 공유 인스턴스를 전달받는다.
    public func preprocess(
        sourceBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform,
        displayWidth: Int,
        displayHeight: Int,
        ciContext: CIContext
    ) throws -> CVPixelBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
        guard status == kCVReturnSuccess, let outputBuffer = pixelBufferOut else {
            throw EngineError(
                code: .decodeFailed,
                messageKo: "전처리 출력 버퍼 생성 실패 (CVReturn=\(status)).",
                recovery: "다시 시도하세요."
            )
        }
        poolAcquisitionCount += 1
        if distinctBufferIdentifiers.count < Self.distinctBuffersCap {
            distinctBufferIdentifiers.insert(ObjectIdentifier(outputBuffer))
        }

        let sourceImage = CIImage(cvPixelBuffer: sourceBuffer)
        let rotated = sourceImage.transformed(by: preferredTransform)
        // 회전 후 extent.origin이 (0,0)이 아닐 수 있으므로 원점으로 되돌린다 (architecture.md §4).
        let normalized = rotated.transformed(
            by: CGAffineTransform(translationX: -rotated.extent.origin.x, y: -rotated.extent.origin.y)
        )
        let cropped = normalized.cropped(to: CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight))
        let scaleX = CGFloat(modelInputWidth) / CGFloat(displayWidth)
        let scaleY = CGFloat(modelInputHeight) / CGFloat(displayHeight)
        let scaled = cropped.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        ciContext.render(scaled, to: outputBuffer)
        return outputBuffer
    }
}
