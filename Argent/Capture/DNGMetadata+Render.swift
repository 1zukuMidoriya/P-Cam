import Foundation
import CoreVideo
import CoreGraphics

// Turns parsed DNG tags into the parameters the Metal debayer consumes.

extension DNGMetadata {
    /// Bayer layout from the CFAPattern bytes, or nil if this is not a 2×2 RGGB-family mosaic.
    var bayerPattern: BayerPattern? {
        switch cfaPattern {
        case [0, 1, 1, 2]: return .rggb
        case [1, 0, 2, 1]: return .grbg
        case [1, 2, 0, 1]: return .gbrg
        case [2, 1, 1, 0]: return .bggr
        default: return nil
        }
    }

    /// Mean of the four per-position black levels, in the DNG's sample units.
    var meanBlackLevel: Double {
        blackLevel.isEmpty ? 0 : blackLevel.reduce(0, +) / Double(blackLevel.count)
    }

    /// Everything the Metal debayer needs. `exposureGain` = 2^baselineExposure.
    ///
    /// `levels` are the black and white levels in the pixel buffer's own units (see `BayerLevels`); without
    /// them the DNG's levels are used as they are. The Bayer layout comes from the pixel format when it names
    /// one (it describes the buffer being developed), otherwise from the file. Nil when neither names a layout,
    /// or the levels leave no signal range.
    func developParameters(target: ColorEncoding, sceneKelvin: Double?, pixelFormat: OSType,
                           levels: BayerLevels? = nil,
                           halfResolution: Bool, crop: CGRect) -> RawDevelopParameters? {
        guard let pattern = BayerPattern(pixelFormat: pixelFormat) ?? bayerPattern else { return nil }
        let black = levels?.black ?? meanBlackLevel
        let white = levels?.white ?? whiteLevel
        guard black.isFinite, white.isFinite, white > black else { return nil }

        var shading: LensShadingMap?
        if let size = shadingGridSize(maxColumns: 33, maxRows: 25),
           let grid = lensShadingGrid(columns: size.columns, rows: size.rows) {
            shading = LensShadingMap(columns: grid.columns, rows: grid.rows, gains: grid.gains)
        }

        return RawDevelopParameters(pattern: pattern,
                                    blackLevel: Float(black),
                                    whiteLevel: Float(white),
                                    whiteBalanceGains: whiteBalanceGains(),
                                    cameraToTarget: cameraToTargetMatrix(target: target.gamut, sceneKelvin: sceneKelvin),
                                    exposureGain: Float(pow(2.0, baselineExposure)),
                                    curve: target.transfer.logCurve,
                                    shading: shading,
                                    halfResolution: halfResolution,
                                    crop: crop)
    }
}
