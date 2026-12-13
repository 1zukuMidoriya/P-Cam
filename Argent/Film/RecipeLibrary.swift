import Foundation

/// Built-in recipes plus the user's own, persisted as JSON in Application Support.
public enum RecipeLibrary {
    private static func builtInID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "A76E0000-0000-4000-8000-%012d", index)) ?? UUID()
    }

    /// Original recipes written for this app, expressed in Fujifilm-style parameters.
    public static let builtIn: [FilmRecipe] = {
        var list: [FilmRecipe] = [
            FilmRecipe(name: "Everyday", notes: "Neutral, true-to-life colour for anything.",
                       simulation: .standard),
            FilmRecipe(name: "Golden Slide", notes: "Warm, punchy slide film for sun and blue skies.",
                       simulation: .classicChrome, dynamicRange: .dr200, highlight: -1, shadow: 1, color: 2,
                       whiteBalance: .daylight, wbShiftRed: 3, wbShiftBlue: -5,
                       colorChromeEffect: .strong, colorChromeFXBlue: .weak,
                       grain: .weak, grainSize: .small, sharpness: 1, clarity: 2),
            FilmRecipe(name: "Soft Portrait 400", notes: "Pastel skin tones with open shadows. Overexpose slightly.",
                       simulation: .classicChrome, dynamicRange: .dr400, highlight: -1, shadow: -1, color: 2,
                       whiteBalance: .daylight, wbShiftRed: 4, wbShiftBlue: -5,
                       colorChromeEffect: .strong, colorChromeFXBlue: .weak,
                       grain: .strong, grainSize: .small, sharpness: -2, clarity: -2,
                       exposureCompensation: 0.67),
            FilmRecipe(name: "Sunday Negative", notes: "Consumer colour negative: teal shadows, deep reds.",
                       simulation: .classicNeg, dynamicRange: .dr200, highlight: 0, shadow: 1, color: 1,
                       wbShiftRed: 2, wbShiftBlue: -3,
                       colorChromeEffect: .weak,
                       grain: .weak, grainSize: .small, sharpness: -1),
            FilmRecipe(name: "Green Negative", notes: "Cooler drugstore-film look with green-leaning shadows.",
                       simulation: .classicNeg, dynamicRange: .dr400, highlight: -1, shadow: 2, color: 0,
                       whiteBalance: .kelvin(5000), wbShiftRed: -2, wbShiftBlue: -2,
                       colorChromeFXBlue: .weak,
                       grain: .strong, grainSize: .small, sharpness: -2),
            FilmRecipe(name: "Pacific Slide", notes: "Saturated landscape slide film. Deep blues and greens.",
                       simulation: .vivid, dynamicRange: .dr100, highlight: 1, shadow: 1, color: 2,
                       whiteBalance: .daylight, wbShiftRed: 1, wbShiftBlue: -1,
                       colorChromeEffect: .strong, colorChromeFXBlue: .strong, sharpness: 1),
            FilmRecipe(name: "City Chrome", notes: "Muted, contrasty documentary colour.",
                       simulation: .classicChrome, dynamicRange: .dr200, highlight: 1, shadow: 2, color: -1,
                       wbShiftRed: 1, wbShiftBlue: -2,
                       grain: .weak, grainSize: .small, clarity: 1),
            FilmRecipe(name: "Summer Real", notes: "Clean, faithful colour with a little extra warmth.",
                       simulation: .realAce, dynamicRange: .dr200, highlight: -0.5, shadow: 0, color: 3,
                       wbShiftRed: 2, wbShiftBlue: -3,
                       colorChromeEffect: .strong),
            FilmRecipe(name: "Nostalgia", notes: "Amber highlights and rich shadows, like an old print.",
                       simulation: .nostalgicNeg, dynamicRange: .dr200, highlight: -1, shadow: -0.5, color: 1,
                       whiteBalance: .daylight, wbShiftRed: 2, wbShiftBlue: -4,
                       colorChromeEffect: .weak,
                       grain: .weak, grainSize: .small, sharpness: -1),
            FilmRecipe(name: "Cinema Teal", notes: "Low-contrast motion-picture look with cool shadows.",
                       simulation: .cine, dynamicRange: .dr400, highlight: -1, shadow: 0, color: 3,
                       whiteBalance: .kelvin(5200), wbShiftRed: -2, wbShiftBlue: 3,
                       colorChromeEffect: .weak, colorChromeFXBlue: .strong,
                       grain: .weak, grainSize: .large, sharpness: -2),
            FilmRecipe(name: "Night Tungsten", notes: "Tungsten-balanced night film: cool streets, glowing lamps.",
                       simulation: .cine, dynamicRange: .dr400, highlight: -2, shadow: -1, color: 4,
                       whiteBalance: .kelvin(3400), wbShiftRed: -3, wbShiftBlue: 4,
                       colorChromeFXBlue: .weak,
                       grain: .strong, grainSize: .large, sharpness: -2, clarity: -2),
            FilmRecipe(name: "Faded Print", notes: "Flat, washed-out print left in the sun.",
                       simulation: .proNegStd, dynamicRange: .dr400, highlight: -2, shadow: -2, color: -1,
                       wbShiftRed: 2, wbShiftBlue: -1,
                       grain: .strong, grainSize: .large, sharpness: -3, clarity: -3),
            FilmRecipe(name: "Studio Neutral", notes: "Controlled contrast and gentle skin tones.",
                       simulation: .proNegHi),
            FilmRecipe(name: "Bleach", notes: "Silver-retention look: hard contrast, drained colour.",
                       simulation: .bleachBypass, dynamicRange: .dr100, highlight: 1, shadow: 1, color: -1,
                       grain: .strong, grainSize: .small, clarity: 2),
            FilmRecipe(name: "Street Mono", notes: "Pushed black-and-white with bite and heavy grain.",
                       simulation: .acros, dynamicRange: .dr200, highlight: 2, shadow: 3,
                       grain: .strong, grainSize: .large, sharpness: 1, clarity: 2),
            FilmRecipe(name: "Red Filter Sky", notes: "Dramatic dark skies through a red filter.",
                       simulation: .acrosRed, dynamicRange: .dr100, highlight: 1, shadow: 2,
                       grain: .weak, grainSize: .small),
            FilmRecipe(name: "Soft Mono", notes: "Gentle, slightly warm monochrome.",
                       simulation: .mono, dynamicRange: .dr400, highlight: -1, shadow: -1,
                       grain: .weak, grainSize: .small, monoWarmCool: 2),
            FilmRecipe(name: "Albumen", notes: "Sepia-toned antique print.",
                       simulation: .sepia, dynamicRange: .dr200, highlight: -1, shadow: 0,
                       grain: .weak, grainSize: .large, sharpness: -2)
        ]
        for i in list.indices {
            list[i].id = builtInID(i + 1)
            list[i].isBuiltIn = true
        }
        return list
    }()

    // MARK: Persistence

    private static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Recipes.json")
    }

    public static func loadUserRecipes() -> [FilmRecipe] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        return (try? JSONDecoder().decode([FilmRecipe].self, from: data)) ?? []
    }

    public static func saveUserRecipes(_ recipes: [FilmRecipe]) {
        let url = storeURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recipes.filter { !$0.isBuiltIn }).write(to: url, options: .atomic)
        } catch {
            // Saving recipes is best effort; the in-memory list stays authoritative for this launch.
        }
    }
}
