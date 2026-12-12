// 픽스처 프레임 콘텐츠 렌더러 — 프레임 인덱스로 결정되는 대각선 그라디언트 + 이동 사각형
import Foundation
import CoreVideo

public enum FixtureRenderer {
    /// BGRA 픽셀버퍼에 프레임 인덱스 결정형 콘텐츠를 채운다.
    /// - 대각선 그라디언트: (x+y+frameIndex)를 256으로 wrap
    /// - 밝은 이동 사각형: 위치가 frameIndex를 인코딩 (x = i*7 mod width 등) — 프레임 식별 검증용
    /// - sceneCutEverySeconds가 있으면 N초 구간(bucket)마다 그라디언트 오프셋이 하드컷된다
    public static func render(
        into pixelBuffer: CVPixelBuffer,
        frameIndex: Int,
        width: Int,
        height: Int,
        fps: Double,
        sceneCutEverySeconds: Double?
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        var bucket = 0
        if let interval = sceneCutEverySeconds, interval > 0, fps > 0 {
            let seconds = Double(frameIndex) / fps
            bucket = Int(seconds / interval)
        }
        // 리뷰 C3 — 실측으로 발견: 이전 버전은 그라디언트 값을 wraparound(&+)로 밀었는데, (x+y+frameIndex)가
        // 이미 0..255를 고르게 순환하는 값이라 wraparound 오프셋은 값의 "위치"만 relabel할 뿐 도수분포
        // (histogram) 모양 자체는 거의 그대로 보존한다 — 즉 히스토그램 기반 장면전환 검출로는 원리적으로
        // 감지가 거의 불가능한 설계였다(실측: cut 경계 L1거리 0.066 vs 비-cut 구간 0.06, 거의 구분 불가).
        // 대신 bucket마다 서로 다른 밝기 bias를 **clamp(포화)**로 적용한다 — 절반 가까운 픽셀이 0 또는
        // 255로 눌려 도수분포 모양 자체가 크게 달라지므로 히스토그램 L1 거리로 뚜렷이 검출된다.
        let bucketBiases = [0, -140, 140, -70]
        let bucketBias = bucketBiases[bucket % bucketBiases.count]

        let squareSize = max(20, min(width, height) / 8)
        let boundedWidth = max(1, width - squareSize)
        let boundedHeight = max(1, height - squareSize)
        let squareX = (frameIndex * 7) % boundedWidth
        let squareY = (frameIndex * 13) % boundedHeight

        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            let inSquareRow = y >= squareY && y < squareY + squareSize
            for x in 0..<width {
                let offset = x * 4
                let inSquare = inSquareRow && x >= squareX && x < squareX + squareSize
                if inSquare {
                    row[offset + 0] = 255 // B
                    row[offset + 1] = 255 // G
                    row[offset + 2] = 255 // R
                    row[offset + 3] = 255 // A
                } else {
                    let diagonal = (x + y + frameIndex) % 256
                    let biased = diagonal + bucketBias
                    let value = UInt8(max(0, min(255, biased)))
                    row[offset + 0] = value          // B
                    row[offset + 1] = value &+ 40    // G
                    row[offset + 2] = value &+ 80    // R
                    row[offset + 3] = 255            // A
                }
            }
        }
    }

    /// A16: 4개 비대칭 코너 마커 — TL/TR/BL/BR에 서로 뚜렷이 다른 luma(250/180/120/60) 32×32 블록,
    /// 나머지는 어두운 배경(luma 20). B=G=R로 채워 gray 스타일(RGB→grayscale 붕괴)에서도 luma 값이
    /// 그대로 보존된다 — 회전/미러링 후 "어느 코너가 어디로 이동했는지"를 luma만으로 판별 가능하게 한다
    /// (기존 portrait 프로파일은 세로 여부만 확인했고 코너 대응까지는 증명하지 못했다).
    /// raw 버퍼 좌표계는 row-major top-down(y=0이 최상단 행)이다 — 회전은 AVAssetWriterInput.transform
    /// (preferredTransform)으로 별도 적용되며 이 함수는 raw(무회전) 콘텐츠만 그린다.
    public static func renderCornerMarkers(into pixelBuffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        let markerSize = 32
        let backgroundLuma: UInt8 = 20
        let markers: [(luma: UInt8, xStart: Int, yStart: Int)] = [
            (250, 0, 0),                                   // TL(raw)
            (180, width - markerSize, 0),                   // TR(raw)
            (120, 0, height - markerSize),                  // BL(raw)
            (60, width - markerSize, height - markerSize)   // BR(raw)
        ]

        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                var luma = backgroundLuma
                for marker in markers where x >= marker.xStart && x < marker.xStart + markerSize
                    && y >= marker.yStart && y < marker.yStart + markerSize {
                    luma = marker.luma
                    break
                }
                let offset = x * 4
                row[offset + 0] = luma // B
                row[offset + 1] = luma // G
                row[offset + 2] = luma // R
                row[offset + 3] = 255  // A
            }
        }
    }
}
