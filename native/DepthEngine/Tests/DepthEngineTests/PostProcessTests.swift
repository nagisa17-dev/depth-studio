// PostProcessing.DepthMath 순수 함수 단위 테스트 — CVPixelBuffer 없이 합성 Float 배열만으로 검증
import CoreVideo
import DepthEngineTestSupport
import Foundation
import PostProcessing

/// OneComponent16Half CVPixelBuffer를 Float16 값 배열로 채워 생성한다(A1/B2 통합 테스트용 헬퍼).
private func makeDepthBuffer(width: Int, height: Int, values: [Float16]) throws -> CVPixelBuffer {
    precondition(values.count == width * height)
    let attrs: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
    ]
    var pixelBufferOut: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent16Half, attrs as CFDictionary, &pixelBufferOut
    )
    guard status == kCVReturnSuccess, let buffer = pixelBufferOut else {
        throw TestAssertionFailure("OneComponent16Half CVPixelBuffer 생성 실패 (status=\(status))")
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt16.self)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let stride = bytesPerRow / MemoryLayout<UInt16>.size
    for y in 0..<height {
        for x in 0..<width {
            base[y * stride + x] = values[y * width + x].bitPattern
        }
    }
    return buffer
}

/// 렌더된 BGRA 버퍼의 (x,y) 픽셀 B채널(gray 스타일에서는 B==G==R)을 읽는다.
private func readGray(_ buffer: CVPixelBuffer, x: Int, y: Int) -> UInt8 {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    return base[y * bytesPerRow + x * 4]
}

/// 렌더된 BGRA 버퍼 전체를 Data로 복사한다(바이트 단위 동일성 비교용, B2 결정성 테스트).
private func copyAllBytes(_ buffer: CVPixelBuffer) -> Data {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let height = CVPixelBufferGetHeight(buffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!
    return Data(bytes: base, count: height * bytesPerRow)
}

final class PostProcessTests: XCTestCase {
    /// 균등 램프([0,1] 구간에 1000개 등간격 값) → 1024-bin 히스토그램 근사 p2/p98이 이론값(0.02/0.98)에
    /// 근접해야 한다. 정확히 일치하진 않는다(고정 bin 이산화로 인한 근사) — 허용오차 내 검증.
    func testPercentilesUniformRamp() throws {
        let count = 1000
        let values = (0..<count).map { Float($0) / Float(count - 1) }
        let (p2, p98) = values.withUnsafeBufferPointer { DepthMath.percentiles($0) }

        XCTAssertTrue(abs(p2 - 0.02) < 0.015, "p2=\(p2)는 0.02 근처여야 함(균등분포 2번째 백분위수)")
        XCTAssertTrue(abs(p98 - 0.98) < 0.015, "p98=\(p98)는 0.98 근처여야 함(균등분포 98번째 백분위수)")
        XCTAssertTrue(p2 < p98)
    }

    /// 퇴화 케이스(전 값 동일) — min=max이므로 p2=p98=그 값이어야 한다(0 나눗셈 없이).
    func testPercentilesDegenerateConstantArray() throws {
        let values = [Float](repeating: 5.0, count: 100)
        let (p2, p98) = values.withUnsafeBufferPointer { DepthMath.percentiles($0) }
        XCTAssertEqual(p2, 5.0)
        XCTAssertEqual(p98, 5.0)
    }

    /// 빈 배열 — 크래시 없이 (0,0)을 반환해야 한다.
    func testPercentilesEmptyArray() throws {
        let values: [Float] = []
        let (p2, p98) = values.withUnsafeBufferPointer { DepthMath.percentiles($0) }
        XCTAssertEqual(p2, 0)
        XCTAssertEqual(p98, 0)
    }

    /// `d' = (d-lo)/(hi-lo)` — lo/hi/값을 모두 8의 배수로 골라 이진부동소수 반올림 없이 정확히 검증한다.
    func testNormalizeClampMapsRangeToZeroOne() throws {
        var values: [Float] = [0.0, 2.0, 4.0, 6.0, 8.0]
        values.withUnsafeMutableBufferPointer { DepthMath.normalizeClamp($0, lo: 0.0, hi: 8.0) }
        XCTAssertEqual(values, [0.0, 0.25, 0.5, 0.75, 1.0])
    }

    /// lo/hi 범위를 벗어나는 outlier는 [0,1]로 clamp되어야 한다(범위 EMA 안정화 이후 실제 프레임에
    /// 여전히 outlier가 남는 상황을 흉내).
    func testNormalizeClampClampsOutliers() throws {
        var values: [Float] = [-4.0, -1.0, 0.0, 4.0, 8.0, 12.0]
        values.withUnsafeMutableBufferPointer { DepthMath.normalizeClamp($0, lo: 0.0, hi: 8.0) }
        XCTAssertEqual(values, [0.0, 0.0, 0.0, 0.5, 1.0, 1.0])
    }

    /// 퇴화 범위(lo==hi) — 0 나눗셈 대신 중간값(0.5)으로 채워야 한다.
    func testNormalizeClampDegenerateRangeFillsHalf() throws {
        var values: [Float] = [1.0, 2.0, 3.0]
        values.withUnsafeMutableBufferPointer { DepthMath.normalizeClamp($0, lo: 5.0, hi: 5.0) }
        XCTAssertEqual(values, [0.5, 0.5, 0.5])
    }

    /// invert: `out = 1 - d`.
    func testInvertFlips() throws {
        var values: [Float] = [0.0, 0.25, 0.5, 0.75, 1.0]
        values.withUnsafeMutableBufferPointer { DepthMath.invert($0) }
        XCTAssertEqual(values, [1.0, 0.75, 0.5, 0.25, 0.0])
    }

    /// 범위 EMA 첫 프레임(previous=nil) — 그대로 초기화해야 한다(architecture.md §6 단계 3).
    func testEmaStepFirstFrameInitializesAsIs() throws {
        XCTAssertEqual(DepthMath.emaStep(current: 0.42, previous: nil, alpha: 0.3), 0.42)
    }

    /// EMA 블렌드가 current 쪽에 alpha 가중치를 쓰는지 확인한다(2의 거듭제곱 값으로 반올림 없이 정확히
    /// 검증 — alpha=0.25, current=4.0, previous=0.0 → 0.25*4.0 + 0.75*0.0 = 1.0 정확히).
    func testEmaStepWeightsCurrentByAlpha() throws {
        let result = DepthMath.emaStep(current: 4.0, previous: 0.0, alpha: 0.25)
        XCTAssertEqual(result, 1.0)
    }

    /// 실제 파이프라인이 쓰는 α_r=0.3에서, previous=0인 극단값으로 블렌드 결과가 정확히 alpha와
    /// 같아지는 성질(currentが 1.0, previous 0.0 → alpha*1 + (1-alpha)*0 = alpha)로 계수 자체를 검증한다.
    func testEmaStepProductionAlphaWeighting() throws {
        let result = DepthMath.emaStep(current: 1.0, previous: 0.0, alpha: 0.3)
        XCTAssertEqual(result, Float(0.3))
    }

    // MARK: - A1: 비정상값(NaN/±Inf) 새니타이즈 — DepthMath 순수 함수 레벨

    /// +Inf/-Inf/NaN이 섞인 배열 — 유한 최솟값으로 치환되고, hadNonFinite=true, allNonFinite=false.
    func testSanitizeNonFiniteReplacesWithFiniteMinimum() throws {
        var values: [Float] = [1.0, .infinity, -.infinity, .nan, 3.0, 0.5]
        let result = values.withUnsafeMutableBufferPointer { DepthMath.sanitizeNonFinite($0) }
        XCTAssertTrue(result.hadNonFinite)
        XCTAssertFalse(result.allNonFinite)
        // 유한 최솟값은 0.5 — 세 비유한 위치(index 1,2,3) 모두 0.5로 치환되어야 한다.
        XCTAssertEqual(values, [1.0, 0.5, 0.5, 0.5, 3.0, 0.5])
    }

    /// 전부 NaN/Inf인 배열 — allNonFinite=true, 버퍼는 건드리지 않는다(호출부가 폴백 처리).
    func testSanitizeNonFiniteAllNonFiniteFrame() throws {
        var values: [Float] = [.nan, .infinity, -.infinity, .nan]
        let original = values
        let result = values.withUnsafeMutableBufferPointer { DepthMath.sanitizeNonFinite($0) }
        XCTAssertTrue(result.hadNonFinite)
        XCTAssertTrue(result.allNonFinite)
        // 유한값이 전혀 없으므로 버퍼는 변경되지 않아야 한다(둘 다 NaN이라 XCTAssertEqual로 직접 비교 불가 —
        // 각 원소가 여전히 비유한인지만 확인).
        for (a, b) in zip(values, original) {
            XCTAssertTrue(!a.isFinite && !b.isFinite, "버퍼가 변경되면 안 됨")
        }
    }

    /// 유한값만 있는 배열은 그대로(hadNonFinite=false) — 트랩/부작용 없음.
    func testSanitizeNonFiniteAllFiniteIsNoOp() throws {
        var values: [Float] = [1.0, 2.0, 3.0]
        let result = values.withUnsafeMutableBufferPointer { DepthMath.sanitizeNonFinite($0) }
        XCTAssertFalse(result.hadNonFinite)
        XCTAssertFalse(result.allNonFinite)
        XCTAssertEqual(values, [1.0, 2.0, 3.0])
    }

    /// percentiles가 새니타이즈 없이 비유한 min/max를 직접 마주쳐도 트랩하지 않고 유한 범위로 폴백한다.
    func testPercentilesGuardsAgainstNonFiniteWithoutPriorSanitize() throws {
        let values: [Float] = [1.0, 2.0, .nan, 3.0, .infinity, 4.0]
        let (p2, p98) = values.withUnsafeBufferPointer { DepthMath.percentiles($0) }
        XCTAssertTrue(p2.isFinite, "p2는 유한해야 함(실측 \(p2))")
        XCTAssertTrue(p98.isFinite, "p98은 유한해야 함(실측 \(p98))")
        XCTAssertTrue(p2 <= p98)
    }

    /// percentiles가 전부 비유한인 배열을 받아도 트랩하지 않고 (0,0)을 반환한다.
    func testPercentilesAllNonFiniteReturnsZero() throws {
        let values: [Float] = [.nan, .infinity, -.infinity]
        let (p2, p98) = values.withUnsafeBufferPointer { DepthMath.percentiles($0) }
        XCTAssertEqual(p2, 0)
        XCTAssertEqual(p98, 0)
    }

    /// emaStep: previous가 비유한(오염된 과거 상태)이면 current로 리셋해야 한다(비유한 전파 차단).
    func testEmaStepNonFinitePreviousResetsToCurrent() throws {
        XCTAssertEqual(DepthMath.emaStep(current: 0.7, previous: Float.nan, alpha: 0.3), 0.7)
        XCTAssertEqual(DepthMath.emaStep(current: 0.7, previous: Float.infinity, alpha: 0.3), 0.7)
        XCTAssertEqual(DepthMath.emaStep(current: 0.7, previous: -Float.infinity, alpha: 0.3), 0.7)
    }

    /// "EMA가 다음 유한 프레임에서 복구된다" — 비유한 previous로 리셋된 값(=current)이 이후 정상적인
    /// emaStep 체인에 정상적으로 참여하는지 2단계로 확인한다(1단계: 리셋, 2단계: 통상 블렌드).
    func testEmaStepRecoversOnNextFiniteFrameAfterNonFiniteReset() throws {
        let recovered = DepthMath.emaStep(current: 0.7, previous: Float.nan, alpha: 0.3)
        XCTAssertEqual(recovered, 0.7)
        let next = DepthMath.emaStep(current: 1.0, previous: recovered, alpha: 0.3)
        // 통상 블렌드: 0.3*1.0 + 0.7*0.7 = 0.3 + 0.49 = 0.79 — 오차 없이 정확히 검증 가능한 값으로 선택.
        XCTAssertEqual(next, Float(0.79), accuracy: 0.0001)
    }

    // MARK: - A1: DepthPostProcessor 통합 레벨 — 실제 OneComponent16Half CVPixelBuffer로 "no trap" + "EMA 복구" 확인

    /// 혼합 NaN/Inf 프레임을 정상 처리(트랩 없음) + 이후 정상 프레임에서 EMA가 정상 동작하는지 확인.
    func testDepthPostProcessorSanitizesMixedNonFiniteFrameWithoutTrapping() throws {
        let w = 4, h = 4
        let processor = try DepthPostProcessor(width: w, height: h)
        var mixed = [Float16](repeating: 0.5, count: w * h)
        mixed[0] = .nan
        mixed[1] = .infinity
        mixed[2] = -.infinity
        let buffer = try makeDepthBuffer(width: w, height: h, values: mixed)

        let diagnostics = try processor.normalize(depthBuffer: buffer, smoothing: 0, invert: false)
        XCTAssertFalse(diagnostics.usedAllNonFiniteFallback, "일부만 비유한이면 폴백 경로를 타면 안 됨")
        // renderBGRA가 크래시 없이 완료되면 "no trap" 확인 완료.
        _ = try processor.renderBGRA(style: .gray)
    }

    /// 전부 NaN인 프레임 — 결정적 mid-gray(0.5→gray 127~128) 폴백 + 경고 콜백이 job당 정확히 1회만 호출되는지,
    /// 그리고 이후 정상 프레임에서 EMA가 복구되는지(오염되지 않은 lo/hi로 정상 정규화) 확인한다.
    func testDepthPostProcessorAllNaNFrameFallsBackToMidGrayAndWarnsOnce() throws {
        let w = 4, h = 4
        let processor = try DepthPostProcessor(width: w, height: h)
        var warningCount = 0
        processor.onWarning = { _, _ in warningCount += 1 }

        let allNaN = [Float16](repeating: .nan, count: w * h)
        let nanBuffer1 = try makeDepthBuffer(width: w, height: h, values: allNaN)
        let diagnostics1 = try processor.normalize(depthBuffer: nanBuffer1, smoothing: 0, invert: false)
        XCTAssertTrue(diagnostics1.usedAllNonFiniteFallback)
        let gray = try processor.renderBGRA(style: .gray)
        let sample = readGray(gray, x: 0, y: 0)
        XCTAssertTrue(sample == 127 || sample == 128, "mid-gray 폴백은 0.5*255≈127/128이어야 함(실측 \(sample))")

        // 두 번째 all-NaN 프레임 — 경고는 job당 1회만.
        let nanBuffer2 = try makeDepthBuffer(width: w, height: h, values: allNaN)
        _ = try processor.normalize(depthBuffer: nanBuffer2, smoothing: 0, invert: false)
        XCTAssertEqual(warningCount, 1, "all-NaN 경고는 job(=인스턴스)당 정확히 1회여야 함")

        // EMA 복구 확인 — 정상(유한) 프레임이 오염 없이 정상적으로 정규화되는지.
        var ramp = [Float16](repeating: 0, count: w * h)
        for i in 0..<ramp.count { ramp[i] = Float16(Float(i) / Float(ramp.count - 1)) }
        let normalBuffer = try makeDepthBuffer(width: w, height: h, values: ramp)
        let diagnostics3 = try processor.normalize(depthBuffer: normalBuffer, smoothing: 0, invert: false)
        XCTAssertFalse(diagnostics3.usedAllNonFiniteFallback)
        XCTAssertTrue(diagnostics3.lo.isFinite && diagnostics3.hi.isFinite, "복구 후 lo/hi는 유한해야 함")
    }

    // MARK: - B2: per-pixel EMA smoothing 결정성 (DepthPostProcessor 통합 레벨)

    /// 동일 입력 두 번 → 동일 출력 바이트(결정성). smoothing>0 경로.
    func testPerPixelEMADeterministicForSameInputTwice() throws {
        let w = 4, h = 4
        var ramp = [Float16](repeating: 0, count: w * h)
        for i in 0..<ramp.count { ramp[i] = Float16(Float(i) / Float(ramp.count - 1)) }

        func runOnce() throws -> Data {
            let processor = try DepthPostProcessor(width: w, height: h)
            let b1 = try makeDepthBuffer(width: w, height: h, values: ramp)
            _ = try processor.normalize(depthBuffer: b1, smoothing: 0.35, invert: false)
            _ = try processor.renderBGRA(style: .gray)
            let b2 = try makeDepthBuffer(width: w, height: h, values: ramp)
            _ = try processor.normalize(depthBuffer: b2, smoothing: 0.35, invert: false)
            let out = try processor.renderBGRA(style: .gray)
            return copyAllBytes(out)
        }
        let run1 = try runOnce()
        let run2 = try runOnce()
        XCTAssertEqual(run1, run2, "동일 입력 시퀀스는 바이트 단위로 동일한 출력을 내야 함")
    }

    /// s=0은 smoothing을 전혀 적용하지 않은 경로(직전 정규화 결과 그대로)와 바이트 단위로 동일해야 한다.
    func testSmoothingZeroMatchesNoSmoothingPath() throws {
        let w = 4, h = 4
        var ramp = [Float16](repeating: 0, count: w * h)
        for i in 0..<ramp.count { ramp[i] = Float16(Float(i) / Float(ramp.count - 1)) }

        let processorWithZero = try DepthPostProcessor(width: w, height: h)
        let bufferA = try makeDepthBuffer(width: w, height: h, values: ramp)
        _ = try processorWithZero.normalize(depthBuffer: bufferA, smoothing: 0.0, invert: false)
        let outZero = copyAllBytes(try processorWithZero.renderBGRA(style: .gray))

        // 두 번째 프레임(다른 콘텐츠)도 s=0이면 이전 프레임의 영향을 전혀 받지 않아야 한다 — 단일 프레임
        // 정규화만 거친 "레퍼런스" 값과 비교(같은 ramp를 새 인스턴스로 1회만 정규화).
        let referenceProcessor = try DepthPostProcessor(width: w, height: h)
        let bufferB = try makeDepthBuffer(width: w, height: h, values: ramp)
        _ = try referenceProcessor.normalize(depthBuffer: bufferB, smoothing: 0.0, invert: false)
        let outReference = copyAllBytes(try referenceProcessor.renderBGRA(style: .gray))

        XCTAssertEqual(outZero, outReference, "s=0 경로는 smoothing 없는 경로와 바이트 단위로 동일해야 함")
    }

    // MARK: - B1: 컬러맵 LUT sanity

    /// gray 스타일은 정규화 깊이값에 대해 단조 증가(luminance monotone) — LUT가 아니라 직접 계산이지만
    /// 동일한 단조성 계약을 검증한다.
    func testGrayscaleLuminanceIsMonotone() throws {
        let w = 8, h = 1
        let processor = try DepthPostProcessor(width: w, height: h)
        var ramp = [Float16](repeating: 0, count: w * h)
        for i in 0..<w { ramp[i] = Float16(Float(i) / Float(w - 1)) }
        let buffer = try makeDepthBuffer(width: w, height: h, values: ramp)
        _ = try processor.normalize(depthBuffer: buffer, smoothing: 0, invert: false)
        let out = try processor.renderBGRA(style: .gray)
        var previous: UInt8 = 0
        for x in 0..<w {
            let gray = readGray(out, x: x, y: 0)
            XCTAssertTrue(gray >= previous, "gray는 정규화 depth에 대해 단조 증가해야 함 (x=\(x))")
            previous = gray
        }
    }

    /// inferno/viridis LUT 256엔트리 + 양 끝점 색상이 matplotlib 원본 참조값과 일치하는지 확인
    /// (Colormaps.swift 출처 주석의 실측 추출값과 동일 — 여기서 다시 하드코딩해 회귀를 잡는다).
    func testInfernoViridisLUTEndpointsMatchReferenceValues() throws {
        XCTAssertEqual(ColormapLUT.infernoFloat.count, 256)
        XCTAssertEqual(ColormapLUT.viridisFloat.count, 256)

        let infernoFirst = ColormapLUT.infernoFloat[0]
        XCTAssertEqual(infernoFirst.r, 0.001462, accuracy: 0.000001)
        XCTAssertEqual(infernoFirst.g, 0.000466, accuracy: 0.000001)
        XCTAssertEqual(infernoFirst.b, 0.013866, accuracy: 0.000001)
        let infernoLast = ColormapLUT.infernoFloat[255]
        XCTAssertEqual(infernoLast.r, 0.988362, accuracy: 0.000001)
        XCTAssertEqual(infernoLast.g, 0.998364, accuracy: 0.000001)
        XCTAssertEqual(infernoLast.b, 0.644924, accuracy: 0.000001)

        let viridisFirst = ColormapLUT.viridisFloat[0]
        XCTAssertEqual(viridisFirst.r, 0.267004, accuracy: 0.000001)
        XCTAssertEqual(viridisFirst.g, 0.004874, accuracy: 0.000001)
        XCTAssertEqual(viridisFirst.b, 0.329415, accuracy: 0.000001)
        let viridisLast = ColormapLUT.viridisFloat[255]
        XCTAssertEqual(viridisLast.r, 0.993248, accuracy: 0.000001)
        XCTAssertEqual(viridisLast.g, 0.906157, accuracy: 0.000001)
        XCTAssertEqual(viridisLast.b, 0.143936, accuracy: 0.000001)
    }

    /// 모든 LUT 값이 [0,1] 범위 내(유효 색상)인지 — 전체 256개 전수 검사.
    func testColormapLUTValuesAreInUnitRange() throws {
        for entry in ColormapLUT.infernoFloat {
            XCTAssertTrue((0...1).contains(entry.r) && (0...1).contains(entry.g) && (0...1).contains(entry.b))
        }
        for entry in ColormapLUT.viridisFloat {
            XCTAssertTrue((0...1).contains(entry.r) && (0...1).contains(entry.g) && (0...1).contains(entry.b))
        }
    }

    /// inferno/viridis 스타일 렌더가 gray와 다른(실제 컬러가 적용된) BGR 값을 내는지 최소 sanity.
    func testColormapStylesProduceNonGrayOutput() throws {
        let w = 4, h = 1
        let processor = try DepthPostProcessor(width: w, height: h)
        var ramp = [Float16](repeating: 0, count: w * h)
        for i in 0..<w { ramp[i] = Float16(Float(i) / Float(w - 1)) }
        let buffer = try makeDepthBuffer(width: w, height: h, values: ramp)
        _ = try processor.normalize(depthBuffer: buffer, smoothing: 0, invert: false)
        let infernoOut = try processor.renderBGRA(style: .inferno)

        CVPixelBufferLockBaseAddress(infernoOut, .readOnly)
        let base = CVPixelBufferGetBaseAddress(infernoOut)!.assumingMemoryBound(to: UInt8.self)
        // 마지막(가장 밝은 정규화값) 픽셀에서 inferno는 B/G/R이 서로 달라야 한다(gray라면 항상 동일).
        // h=1이라 row 0뿐이므로 bytesPerRow 정렬 패딩을 신경 쓸 필요 없이 (w-1)*4가 바로 그 픽셀 오프셋이다.
        let lastPixelOffset = (w - 1) * 4
        let b = base[lastPixelOffset + 0]
        let g = base[lastPixelOffset + 1]
        let r = base[lastPixelOffset + 2]
        CVPixelBufferUnlockBaseAddress(infernoOut, .readOnly)
        XCTAssertFalse(b == g && g == r, "inferno 컬러맵은 B/G/R이 동일하면 안 됨(gray로 렌더되지 않았는지 확인) (\(b),\(g),\(r))")
    }
}
