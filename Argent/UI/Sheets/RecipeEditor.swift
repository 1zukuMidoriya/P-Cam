import SwiftUI

/// Edits one film recipe. The camera picture shows the recipe while it is being changed; nothing is stored
/// until Save. Built-in recipes are never altered: editing one creates a copy.
struct SheetRecipeEditor: View {
    let model: CameraModel
    @State private var draft: FilmRecipe
    /// The look that was active when the editor opened, put back on Cancel.
    @State private var original: Look
    @State private var finished = false
    @Environment(\.dismiss) private var dismiss

    init(model: CameraModel, recipe: FilmRecipe) {
        self.model = model
        var working = recipe
        if working.isBuiltIn {
            working.id = UUID()
            working.isBuiltIn = false
            working.name = recipe.name + " Custom"
        }
        _draft = State(initialValue: working)
        _original = State(initialValue: model.look)
    }

    private var isExisting: Bool {
        model.recipes.contains { $0.id == draft.id }
    }

    private var hasName: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func restoreOriginal() {
        // Puts the look back without re-applying a recipe's white balance and exposure over the user's.
        model.restoreLook(original)
    }

    private func cancel() {
        finished = true
        restoreOriginal()
        dismiss()
    }

    private func save() {
        finished = true
        var saved = draft
        saved.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.saveRecipe(saved)
        dismiss()
    }

    var body: some View {
        Form {
            RecipeIdentitySection(draft: $draft)
            RecipeFilmSection(draft: $draft)
            RecipeToneSection(draft: $draft)
            if draft.simulation.isMonochrome {
                RecipeMonochromeSection(draft: $draft)
            } else {
                RecipeColourSection(draft: $draft)
            }
            RecipeWhiteBalanceSection(draft: $draft)
            RecipeGrainSection(draft: $draft)
            RecipeDetailSection(draft: $draft)
            RecipeExposureSection(draft: $draft)
        }
        .navigationTitle(isExisting ? "Edit Recipe" : "New Recipe")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(true)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    cancel()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(!hasName)
            }
        }
        .onAppear {
            model.previewRecipe(draft)
        }
        .onChange(of: draft) { old, updated in
            // Typing a name or notes does not change the picture; skip rebuilding the look for it.
            var renamed = old
            renamed.name = updated.name
            renamed.notes = updated.notes
            if renamed != updated {
                model.previewRecipe(updated)
            }
        }
        .onDisappear {
            if !finished {
                restoreOriginal()
            }
        }
    }
}

// MARK: Bindings

/// Lets a whole-number setting drive a slider.
@MainActor
private func sliderValue(_ value: Binding<Int>) -> Binding<Double> {
    Binding<Double>(get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) })
}

@MainActor
private func strengthPicker(_ title: String, selection: Binding<FilmRecipe.Strength>) -> some View {
    Picker(title, selection: selection) {
        ForEach(FilmRecipe.Strength.allCases, id: \.self) { strength in
            Text(strength.label).tag(strength)
        }
    }
}

// MARK: Name

private struct RecipeIdentitySection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            HStack(spacing: 12) {
                SheetSwatchStrip(recipe: draft, width: 96, height: 36)
                Text(draft.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $draft.name)
                .textInputAutocapitalization(.words)
            TextField("Notes", text: $draft.notes, axis: .vertical)
                .lineLimit(1...3)
        } footer: {
            Text("The picture behind this sheet shows the recipe as you change it.")
        }
    }
}

// MARK: Film

private struct RecipeFilmSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            Picker("Film Simulation", selection: $draft.simulation) {
                ForEach(FilmSimulation.allCases) { simulation in
                    Text(simulation.displayName).tag(simulation)
                }
            }
            .pickerStyle(.menu)
            LabeledContent("Dial In As") {
                Text(draft.simulation.approximates)
            }
            Picker("Dynamic Range", selection: $draft.dynamicRange) {
                ForEach(FilmRecipe.DynamicRange.allCases, id: \.self) { range in
                    Text(range.label).tag(range)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Film")
        } footer: {
            Text("\"Dial In As\" is the Fujifilm simulation this look stands in for when you copy a published recipe. "
                 + "Higher dynamic range holds highlights with a gentler roll-off.")
        }
    }
}

// MARK: Tone

private struct RecipeToneSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            SheetSteppedSlider(title: "Highlight", value: $draft.highlight, range: -2...4, step: 0.5,
                               label: SheetFormat.signed)
            SheetSteppedSlider(title: "Shadow", value: $draft.shadow, range: -2...4, step: 0.5,
                               label: SheetFormat.signed)
        } header: {
            Text("Tone")
        } footer: {
            Text("Positive highlight makes bright areas harder and brighter. Positive shadow makes dark areas deeper.")
        }
    }
}

// MARK: Colour

private struct RecipeColourSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            SheetSteppedSlider(title: "Colour", value: sliderValue($draft.color), range: -4...4, step: 1,
                               label: SheetFormat.signed)
            strengthPicker("Colour Chrome Effect", selection: $draft.colorChromeEffect)
            strengthPicker("Colour Chrome FX Blue", selection: $draft.colorChromeFXBlue)
        } header: {
            Text("Colour")
        } footer: {
            Text("Colour Chrome adds depth to strongly saturated colours. FX Blue does the same for blues, such as skies.")
        }
    }
}

private struct RecipeMonochromeSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            SheetSteppedSlider(title: "Warm / Cool", value: sliderValue($draft.monoWarmCool), range: -9...9, step: 1,
                               label: SheetFormat.signed)
            SheetSteppedSlider(title: "Green / Magenta", value: sliderValue($draft.monoMagentaGreen), range: -9...9,
                               step: 1, label: SheetFormat.signed)
        } header: {
            Text("Monochrome Toning")
        } footer: {
            Text("Positive values tone the picture warmer and greener; negative values cooler and more magenta.")
        }
    }
}

// MARK: White balance

private enum RecipeWhiteBalanceKind: String, CaseIterable, Identifiable {
    case auto, daylight, shade, cloudy, fluorescent, incandescent, kelvin

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .daylight: return "Daylight"
        case .shade: return "Shade"
        case .cloudy: return "Cloudy"
        case .fluorescent: return "Fluorescent"
        case .incandescent: return "Incandescent"
        case .kelvin: return "Kelvin"
        }
    }

    init(_ whiteBalance: FilmRecipe.WhiteBalance) {
        switch whiteBalance {
        case .auto: self = .auto
        case .daylight: self = .daylight
        case .shade: self = .shade
        case .cloudy: self = .cloudy
        case .fluorescent: self = .fluorescent
        case .incandescent: self = .incandescent
        case .kelvin: self = .kelvin
        }
    }

    func whiteBalance(kelvin: Int) -> FilmRecipe.WhiteBalance {
        switch self {
        case .auto: return .auto
        case .daylight: return .daylight
        case .shade: return .shade
        case .cloudy: return .cloudy
        case .fluorescent: return .fluorescent
        case .incandescent: return .incandescent
        case .kelvin: return .kelvin(kelvin)
        }
    }
}

private struct RecipeWhiteBalanceSection: View {
    @Binding var draft: FilmRecipe

    private var kind: Binding<RecipeWhiteBalanceKind> {
        Binding(get: { RecipeWhiteBalanceKind(draft.whiteBalance) },
                set: { draft.whiteBalance = $0.whiteBalance(kelvin: draft.whiteBalance.kelvin ?? 5500) })
    }

    private var kelvin: Binding<Double> {
        Binding(get: { Double(draft.whiteBalance.kelvin ?? 5500) },
                set: { draft.whiteBalance = .kelvin(Int(($0 / 50).rounded()) * 50) })
    }

    private var isKelvin: Bool {
        if case .kelvin = draft.whiteBalance { return true }
        return false
    }

    var body: some View {
        Section {
            Picker("White Balance", selection: kind) {
                ForEach(RecipeWhiteBalanceKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.menu)
            if isKelvin {
                SheetSteppedSlider(title: "Temperature", value: kelvin, range: 2500...10000, step: 50,
                                   neutral: -1,
                                   label: { "\(Int($0.rounded())) K" })
            }
            SheetSteppedSlider(title: "Shift Red", value: sliderValue($draft.wbShiftRed), range: -9...9, step: 1,
                               label: SheetFormat.signed)
            SheetSteppedSlider(title: "Shift Blue", value: sliderValue($draft.wbShiftBlue), range: -9...9, step: 1,
                               label: SheetFormat.signed)
        } header: {
            Text("White Balance")
        } footer: {
            Text("The shift is part of the look and previews live. The white balance setting itself is applied to the "
                 + "camera when you save or select the recipe; Auto leaves the camera's white balance alone.")
        }
    }
}

// MARK: Grain

private struct RecipeGrainSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            strengthPicker("Grain", selection: $draft.grain)
                .pickerStyle(.segmented)
            Picker("Grain Size", selection: $draft.grainSize) {
                ForEach(FilmRecipe.GrainSize.allCases, id: \.self) { size in
                    Text(size.label).tag(size)
                }
            }
            .pickerStyle(.segmented)
            .disabled(draft.grain == .off)
        } header: {
            Text("Grain")
        }
    }
}

// MARK: Detail

private struct RecipeDetailSection: View {
    @Binding var draft: FilmRecipe

    var body: some View {
        Section {
            SheetSteppedSlider(title: "Sharpness", value: sliderValue($draft.sharpness), range: -4...4, step: 1,
                               label: SheetFormat.signed)
            SheetSteppedSlider(title: "Noise Reduction", value: sliderValue($draft.noiseReduction), range: -4...4,
                               step: 1, label: SheetFormat.signed)
            SheetSteppedSlider(title: "Clarity", value: sliderValue($draft.clarity), range: -5...5, step: 1,
                               label: SheetFormat.signed)
        } header: {
            Text("Detail")
        } footer: {
            Text("Sharpness, noise reduction and clarity are applied to photos. Video and the live picture use the "
                 + "recipe's colour, tone and grain.")
        }
    }
}

// MARK: Exposure

private struct RecipeExposureSection: View {
    @Binding var draft: FilmRecipe

    /// Exposure compensation in thirds of a stop, the way camera dials count it.
    private var thirds: Binding<Double> {
        Binding(get: { (draft.exposureCompensation * 3).rounded() },
                set: { draft.exposureCompensation = ($0 / 3 * 100).rounded() / 100 })
    }

    var body: some View {
        Section {
            SheetSteppedSlider(title: "Exposure Compensation", value: thirds, range: -9...9, step: 1,
                               label: { SheetFormat.thirds(Int($0.rounded())) })
        } header: {
            Text("Exposure")
        } footer: {
            Text("Applied to the camera when the recipe is selected, unless exposure is fully manual.")
        }
    }
}
