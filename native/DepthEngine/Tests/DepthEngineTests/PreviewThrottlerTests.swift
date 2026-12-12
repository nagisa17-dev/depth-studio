// B4(PreviewThrottler drop-behavior) + B6(자동 축소 판정) 단위 테스트
import CoreVideo
import DepthEngineTestSupport
import DepthPipeline
import Foundation

private func makeDummyPixelBuffer() -> CVPixelBuffer {
    var pixelBufferOut: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBufferOut)
    return pixelBufferOut!
}

final class PreviewThrottlerTests: XCTestCase {
    /// 처리 중(busy)인 동안 들어온 여러 offer는 최신 1개만 남기고 나머지는 drop되며, busy 동안 새 encode가
    /// 추가로 시작되지 않는다 — capacity-1 슬롯 교체 정책(리뷰 B4)의 핵심 계약.
    func testDropsIntermediateFramesWhileBusyKeepsOnlyLatest() throws {
        let encodeStarted = DispatchSemaphore(value: 0)
        let releaseEncode = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var encodeCallCount = 0

        let throttler = PreviewThrottler(
            previewFps: 1_000_000, // 시간 게이트가 테스트를 방해하지 않도록 사실상 무제한으로 설정.
            encode: { _ in
                lock.lock(); encodeCallCount += 1; lock.unlock()
                encodeStarted.signal()
                releaseEncode.wait() // 첫 encode를 인위적으로 붙잡아 "busy" 구간을 만든다.
                return Data([0x01])
            },
            onFrame: { _ in }
        )

        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 0.0)
        XCTAssertEqual(encodeStarted.wait(timeout: .now() + 2), .success, "첫 encode가 시작되어야 함")

        // busy인 동안 두 번 더 offer — buffer2는 슬롯 점유(drop 카운트 없음), buffer3이 buffer2를 교체(drop 1회).
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 1.0)
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 2.0)

        lock.lock(); let countWhileBusy = encodeCallCount; lock.unlock()
        XCTAssertEqual(countWhileBusy, 1, "busy 동안에는 새 encode가 시작되면 안 됨(프레임 루프를 블록하지 않는 정책과 무관하게 큐는 직렬)")
        XCTAssertEqual(throttler.droppedCount, 1, "buffer2가 buffer3으로 교체되며 정확히 1회 drop되어야 함")

        releaseEncode.signal() // 첫 encode 완료 → 대기 중이던 최신(buffer3) 처리 시작.
        XCTAssertEqual(encodeStarted.wait(timeout: .now() + 2), .success, "busy 해제 후 최신 프레임 처리가 시작되어야 함")
        releaseEncode.signal()

        // 두 번째 encode가 실제로 끝날 때까지 짧게 폴링(emittedCount 반영 대기).
        let deadline = Date().addingTimeInterval(2)
        while throttler.emittedCount < 2 && Date() < deadline {
            usleep(1000)
        }
        lock.lock(); let finalCount = encodeCallCount; lock.unlock()
        XCTAssertEqual(finalCount, 2, "busy 해제 후 최신 프레임 1건만 추가 처리되어야 함(buffer2는 완전히 drop됨, 총 2회 encode)")
        XCTAssertEqual(throttler.emittedCount, 2)
    }

    /// previewFps==0이면 offer가 완전히 무시되어야 한다(encode가 전혀 호출되지 않음).
    func testOfferIsNoOpWhenPreviewDisabled() throws {
        var encodeCalled = false
        let throttler = PreviewThrottler(previewFps: 0, encode: { _ in encodeCalled = true; return nil }, onFrame: { _ in })
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 0.0)
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 100.0)
        usleep(50_000)
        XCTAssertFalse(encodeCalled, "previewFps=0(off)이면 encode가 전혀 호출되면 안 됨")
    }

    /// 시간 게이트 — 목표 간격(1/previewFps) 이내의 연속 offer는 drop되어야 한다(busy와 무관하게).
    func testTimeGateDropsFramesFasterThanTargetInterval() throws {
        var encodeCount = 0
        let lock = NSLock()
        let throttler = PreviewThrottler(previewFps: 2, encode: { _ in
            lock.lock(); encodeCount += 1; lock.unlock()
            return Data([0x01])
        }, onFrame: { _ in })

        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 0.0) // 통과(최초)
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 0.1) // 0.5초 간격 미달 — drop
        throttler.offer(makeDummyPixelBuffer(), nowSeconds: 0.4) // 여전히 미달 — drop
        usleep(50_000)
        lock.lock(); let count = encodeCount; lock.unlock()
        XCTAssertEqual(count, 1, "1/2=0.5초 간격 미달 offer는 모두 drop되어야 함(실측 encode 횟수 \(count))")
    }

    // MARK: - B6: preview 자동 축소(5→2fps) 판정

    func testAutoDegradeTriggersWhenThroughputDropsMoreThanFivePercent() throws {
        // 목표 30fps 대비 6% 저하(28.2fps) → 축소 트리거.
        XCTAssertEqual(PreviewThrottler.autoDegradedFps(currentFps: 5, measuredThroughputFps: 28.2, targetFps: 30.0), 2)
    }

    func testAutoDegradeStaysAtFiveWithinTolerance() throws {
        // 목표 대비 4% 저하(28.8fps) → 5% 이내이므로 유지.
        XCTAssertEqual(PreviewThrottler.autoDegradedFps(currentFps: 5, measuredThroughputFps: 28.8, targetFps: 30.0), 5)
    }

    func testAutoDegradeDoesNotFurtherReduceFromTwoOrOff() throws {
        XCTAssertEqual(PreviewThrottler.autoDegradedFps(currentFps: 2, measuredThroughputFps: 1.0, targetFps: 30.0), 2)
        XCTAssertEqual(PreviewThrottler.autoDegradedFps(currentFps: 0, measuredThroughputFps: 1.0, targetFps: 30.0), 0)
    }
}
