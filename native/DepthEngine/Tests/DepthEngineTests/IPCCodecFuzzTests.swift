// IPC 디코더 청크 경계 퍼즈 테스트 — 임의 지점에서 스트림이 잘려도 프레임을 순서대로 복원해야 한다
import DepthEngineTestSupport
import Foundation
import IPCProtocol

final class IPCCodecFuzzTests: XCTestCase {
    func testDecoderRecoversFramesAcrossRandomChunkBoundaries() throws {
        var rng = SeededLCG(seed: 12345)
        let jsonEncoder = JSONEncoder()

        var originalFrames: [IPCFrame] = []
        var stream = Data()

        for i in 0..<50 {
            let header = try jsonEncoder.encode(LogEvent(level: "info", message: "frame-\(i)"))
            let payloadLength = Int.random(in: 0...500, using: &rng)
            var payloadBytes = [UInt8]()
            payloadBytes.reserveCapacity(payloadLength)
            for _ in 0..<payloadLength {
                payloadBytes.append(UInt8.random(in: 0...255, using: &rng))
            }
            let payload = Data(payloadBytes)

            originalFrames.append(IPCFrame(header: header, payload: payload))
            stream.append(IPCFrameEncoder.encode(header: header, payload: payload))
        }

        // 스트림 내부에서 200개의 고유한 랜덤 경계를 뽑아 그 지점들에서 분할한다 (시드 고정 — 재현 가능).
        var interiorBoundaries = Set<Int>()
        while interiorBoundaries.count < 200 {
            let point = Int.random(in: 1..<stream.count, using: &rng)
            interiorBoundaries.insert(point)
        }
        let boundaries = [0] + interiorBoundaries.sorted() + [stream.count]

        let decoder = IPCFrameDecoder()
        var recovered: [IPCFrame] = []
        for i in 1..<boundaries.count {
            let chunk = stream.subdata(in: boundaries[i - 1]..<boundaries[i])
            recovered.append(contentsOf: try decoder.feed(chunk))
        }

        XCTAssertEqual(recovered.count, originalFrames.count)
        XCTAssertEqual(recovered, originalFrames, "임의 경계 분할 후에도 프레임이 순서대로 복원되어야 함")
        XCTAssertTrue(decoder.assertAtBoundary(), "전체 스트림 소비 후 경계에 있어야 함")
    }
}
