import Foundation
import CoreVideo

/// CPU scopes computed from a sparse grid of luma samples.
enum ScopeAnalyzer {
    static let histogramBins = 128
    static let waveformColumns = 96
    static let waveformRows = 64

    /// Sample grid: at most 240 × 160 = 38 400 luma samples per frame.
    private static let maxSampleColumns = 240
    private static let maxSampleRows = 160

    /// Luma histogram (128 bins) and optional waveform (96 columns × 64 rows) from the Y plane of an 8- or 10-bit
    /// biplanar YCbCr buffer. Handles video and full range. Returns nil for unsupported formats.
    ///
    /// `rotation` (clockwise, 0/90/180/270) and `mirrored` describe how the buffer is shown on screen, the same
    /// values the preview uses, so the waveform's horizontal axis follows the displayed picture.
    static func analyze(_ pixelBuffer: CVPixelBuffer,
                        configuration: ScopeConfiguration,
                        rotation: Int = 0,
                        mirrored: Bool = false) -> ScopeData? {
        guard let format = BiPlanarFormat(pixelFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)) else {
            return nil
        }
        var data = ScopeData()
        guard configuration.histogram || configuration.waveform else { return data }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let bytesPerSample = format.bitDepth == 8 ? 1 : 2
        guard width > 0, height > 0, bytesPerRow >= width * bytesPerSample else { return nil }

        let sampleColumns = min(width, maxSampleColumns)
        let sampleRows = min(height, maxSampleRows)
        let black = format.lumaBlack
        let span = format.lumaSpan
        let eightBit = format.bitDepth == 8

        var histogram = [Int](repeating: 0, count: histogramBins)
        var waveform = [Int](repeating: 0, count: configuration.waveform ? waveformColumns * waveformRows : 0)
        var clippedHigh = 0
        var clippedLow = 0

        // Waveform column of each sample row or column, along whichever buffer axis is horizontal on screen.
        let turned = rotation == 90 || rotation == 270
        let alongCount = turned ? sampleRows : sampleColumns
        let reversed = (rotation == 90 || rotation == 180) != mirrored
        let waveColumnOf: [Int] = configuration.waveform ? (0..<alongCount).map { index in
            let along = reversed ? alongCount - 1 - index : index
            return min(along * waveformColumns / alongCount, waveformColumns - 1)
        } : []

        for row in 0..<sampleRows {
            let y = min((row * 2 + 1) * height / (sampleRows * 2), height - 1)
            let line = UnsafeRawPointer(base) + y * bytesPerRow
            for column in 0..<sampleColumns {
                let x = min((column * 2 + 1) * width / (sampleColumns * 2), width - 1)
                let code: Float
                if eightBit {
                    code = Float(line.load(fromByteOffset: x, as: UInt8.self))
                } else {
                    // 10-bit code in the high bits of a little-endian 16-bit word.
                    let word = UInt16(littleEndian: line.load(fromByteOffset: x * 2, as: UInt16.self))
                    code = Float(word >> 6)
                }
                let value = min(max((code - black) / span, 0), 1)

                if value >= 0.985 { clippedHigh += 1 }
                if value <= 0.015 { clippedLow += 1 }

                let bin = min(Int(value * Float(histogramBins)), histogramBins - 1)
                histogram[bin] += 1

                if configuration.waveform {
                    let waveColumn = waveColumnOf[turned ? row : column]
                    let level = min(Int(value * Float(waveformRows)), waveformRows - 1)
                    let waveRow = waveformRows - 1 - level
                    waveform[waveRow * waveformColumns + waveColumn] += 1
                }
            }
        }

        let total = Float(sampleColumns * sampleRows)
        data.clippedHigh = Float(clippedHigh) / total
        data.clippedLow = Float(clippedLow) / total

        if configuration.histogram {
            let tallest = Float(max(histogram.max() ?? 0, 1))
            data.histogram = histogram.map { Float($0) / tallest }
        }

        if configuration.waveform {
            let densest = Float(max(waveform.max() ?? 0, 1))
            // Square root lifts sparse traces so they stay visible next to flat areas.
            data.waveform = waveform.map { (Float($0) / densest).squareRoot() }
            data.waveformColumns = waveformColumns
            data.waveformRows = waveformRows
        }
        return data
    }
}
