import Foundation

/// Black level, white level and clipping ceiling of the Bayer samples in the pixel buffer that the Sensor RAW
/// engine develops. Foundation only, so Tools/run-dng-tests.sh covers it.
///
/// The levels in the DNG that `AVCapturePhoto.fileDataRepresentation()` returns describe the DNG's own samples,
/// and those can sit at a lower bit depth than the pixel buffer: iPhone Bayer DNGs hold 12-bit data
/// (black 528, white 4095) while the `kCVPixelFormatType_14Bayer_*` buffer of the same frame holds 14-bit
/// values (black near 2112). Developing the buffer with the DNG's levels leaves a pedestal of about 44 % of the
/// range: the picture becomes a flat, mostly clipped grey with magenta shadows. So the levels are converted to
/// the buffer's scale, and the frame's own samples confirm which scale it is in.
public struct BayerLevels: Equatable, Sendable {
    /// Black and white level in buffer sample units.
    public var black: Double
    public var white: Double
    /// Buffer sample units per DNG sample unit (1 when they agree).
    public var scale: Double

    public init(black: Double, white: Double, scale: Double) {
        self.black = black
        self.white = white
        self.scale = scale
    }

    /// Samples this close to the largest one count as part of a clipped plateau. Covers the two empty low bits
    /// of 12-bit data in a 14-bit container plus a little noise.
    public static let plateauTolerance = 8

    /// Sparse statistics of one frame, in buffer sample units.
    public struct Statistics: Equatable, Sendable {
        /// The darkest samples (0.05th percentile, so a few dead pixels do not decide it), to within 16 units.
        public var low: Double
        /// Largest sample of each position of the 2×2 block (index = (y & 1) * 2 + (x & 1)).
        public var maximum: [Double]
        /// Samples of each position within `plateauTolerance` of that position's maximum.
        public var atMaximum: [Int]
        /// Samples read.
        public var count: Int

        public init(low: Double, maximum: [Double], atMaximum: [Int], count: Int) {
            self.low = low
            self.maximum = maximum
            self.atMaximum = atMaximum
            self.count = count
        }

        /// Largest sample of the frame.
        public var overallMaximum: Double { maximum.max() ?? 0 }
    }

    /// Reads a 16-bit little-endian single-plane Bayer image on a grid of `step` pixels. The grid is offset by one
    /// pixel on every other row and column, so all four positions of the 2×2 block are sampled.
    /// `samples` must cover `height` rows of `bytesPerRow` bytes.
    public static func statistics(samples: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                                  step: Int = 8) -> Statistics? {
        guard width >= 2, height >= 2, bytesPerRow >= width * 2, step >= 2 else { return nil }
        let columns = (width - 1) / step + 1
        let rows = (height - 1) / step + 1

        func sample(_ column: Int, _ row: Int) -> (value: Int, position: Int)? {
            let x = column * step + (column & 1)
            let y = row * step + (row & 1)
            guard x < width, y < height else { return nil }
            let raw = samples.loadUnaligned(fromByteOffset: y * bytesPerRow + x * 2, as: UInt16.self)
            return (Int(UInt16(littleEndian: raw)), (y & 1) * 2 + (x & 1))
        }

        // Pass 1: coarse histogram (16 units per bin) and the maximum of each position.
        var histogram = [Int](repeating: 0, count: 4096)
        var maximum = [Int](repeating: 0, count: 4)
        var count = 0
        for row in 0..<rows {
            for column in 0..<columns {
                guard let s = sample(column, row) else { continue }
                histogram[s.value >> 4] += 1
                if s.value > maximum[s.position] { maximum[s.position] = s.value }
                count += 1
            }
        }
        guard count > 0 else { return nil }

        // Pass 2: how many samples sit on each position's maximum.
        var atMaximum = [Int](repeating: 0, count: 4)
        for row in 0..<rows {
            for column in 0..<columns {
                guard let s = sample(column, row) else { continue }
                if s.value >= maximum[s.position] - plateauTolerance { atMaximum[s.position] += 1 }
            }
        }

        let wanted = max(1, count / 2000)
        var cumulative = 0
        var lowBin = 0
        for (bin, n) in histogram.enumerated() {
            cumulative += n
            if cumulative >= wanted {
                lowBin = bin
                break
            }
        }
        return Statistics(low: Double(lowBin * 16 + 8),
                          maximum: maximum.map(Double.init),
                          atMaximum: atMaximum,
                          count: count)
    }

    /// Converts the DNG's levels to the buffer's scale.
    ///
    /// - Parameters:
    ///   - declaredBlack, declaredWhite: the DNG's BlackLevel (mean) and WhiteLevel.
    ///   - bufferBits: significant bits the pixel format promises (14 for `14Bayer` formats), nil if unknown.
    ///   - statistics: the first frame's samples. They settle the scale: samples above the DNG's white level
    ///     prove a larger scale, samples well below the scaled black level prove the DNG's scale.
    public static func resolve(declaredBlack: Double, declaredWhite: Double, bufferBits: Int?,
                               statistics: Statistics?) -> BayerLevels {
        let white = max(declaredWhite, 1)
        let black = min(max(declaredBlack, 0), white - 1)
        let dngBits = max(1, Int(ceil(log2(white + 1))))

        var scale = 1.0
        if let bufferBits, bufferBits > dngBits {
            scale = pow(2.0, Double(bufferBits - dngBits))
        }
        if let statistics {
            let brightest = statistics.overallMaximum
            if brightest > white * 1.02 {
                // Samples exist above the DNG's white level: the buffer is at a larger scale. Without a bit depth
                // from the pixel format, take the smallest power of two that fits them.
                if scale == 1 {
                    scale = pow(2.0, ceil(log2((brightest + 1) / (white + 1))))
                }
            } else if scale > 1, black > 0, statistics.low < black * scale * 0.6 {
                // Nothing above the DNG's white level and the darkest samples sit far below the scaled black
                // level: the buffer is at the DNG's own scale.
                scale = 1
            }
        }
        return BayerLevels(black: black * scale, white: (white + 1) * scale - 1, scale: scale)
    }

    /// The sensor's clipping ceiling as a fraction of the white − black range, when the frame shows clipped
    /// highlights: a plateau of identical samples at the top of at least one position of the 2×2 block.
    /// Nil when nothing in the frame is clipped below the white level.
    ///
    /// Real sensors often clip below the declared white level (one iPhone camera measured 3567 against 4095).
    /// Clipping every channel at that ceiling keeps blown highlights white instead of magenta.
    public func saturation(for statistics: Statistics, minimumPlateau: Int = 12) -> Double? {
        let range = white - black
        guard range > 0, statistics.count > 0 else { return nil }
        let needed = max(minimumPlateau, statistics.count / 5000)
        var ceiling: Double?
        for position in 0..<min(statistics.maximum.count, statistics.atMaximum.count)
            where statistics.atMaximum[position] >= needed {
            let level = (statistics.maximum[position] - Double(BayerLevels.plateauTolerance) - black) / range
            // A plateau in the lower half is a flat dark area, not clipping.
            guard level >= 0.5, level < 0.995 else { continue }
            ceiling = min(ceiling ?? level, level)
        }
        return ceiling
    }
}
