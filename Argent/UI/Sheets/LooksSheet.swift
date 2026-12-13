import SwiftUI
import UniformTypeIdentifiers

/// The look gallery: film recipes (built in and the user's own) and imported LUTs. Tapping a look applies it
/// to the live picture straight away.
struct LooksSheet: View {
    let model: CameraModel
    @State private var editing: FilmRecipe?
    @State private var importing = false

    init(model: CameraModel) {
        self.model = model
    }

    /// Files offered by the picker. A `.cube` has no system-wide type, so plain text and generic data are
    /// accepted too; the parser rejects anything that is not a 3D LUT.
    private var importTypes: [UTType] {
        var types: [UTType] = []
        if let cube = UTType(filenameExtension: "cube") { types.append(cube) }
        for fallback in [UTType.plainText, UTType.data] where !types.contains(fallback) {
            types.append(fallback)
        }
        return types
    }

    /// What a freshly imported LUT is assumed to be made for; the user can change it on the LUT's row.
    private var defaultLUTInput: ColorEncoding {
        model.video.encoding.isLog ? model.video.encoding : .appleLog
    }

    private func isSelected(_ recipe: FilmRecipe) -> Bool {
        if case .recipe(let current) = model.look { return current.id == recipe.id }
        return false
    }

    private func duplicate(_ recipe: FilmRecipe) {
        var copy = recipe
        copy.id = UUID()
        copy.isBuiltIn = false
        copy.name = recipe.name + " Copy"
        model.saveRecipe(copy)
    }

    var body: some View {
        SheetScaffold("Looks") {
            List {
                noneSection
                ForEach(LooksGroup.allCases) { group in
                    builtInSection(group)
                }
                userSection
                LooksLUTSection(model: model, importing: $importing)
                LooksBakeSection(model: model)
            }
            .navigationDestination(item: $editing) { recipe in
                SheetRecipeEditor(model: model, recipe: recipe)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: importTypes) { result in
                switch result {
                case .success(let url):
                    model.importLUT(from: url, input: defaultLUTInput)
                case .failure(let error):
                    model.alert = CaptureError("Can't open file", error.localizedDescription)
                }
            }
        }
    }

    private var noneSection: some View {
        Section {
            SheetChoiceRow(title: "None",
                           subtitle: "A neutral picture with no film look.",
                           isSelected: model.look == .none) {
                model.selectLook(.none)
            }
        }
    }

    @ViewBuilder
    private func builtInSection(_ group: LooksGroup) -> some View {
        let recipes = model.recipes.filter { $0.isBuiltIn && LooksGroup(for: $0.simulation) == group }
        if !recipes.isEmpty {
            Section {
                ForEach(recipes) { recipe in
                    LooksRecipeRow(recipe: recipe,
                                   isSelected: isSelected(recipe),
                                   editSymbol: "slider.horizontal.3",
                                   select: { model.selectLook(.recipe(recipe)) },
                                   edit: { editing = recipe })
                        .contextMenu {
                            Button {
                                editing = recipe
                            } label: {
                                Label("Customise", systemImage: "slider.horizontal.3")
                            }
                            Button {
                                duplicate(recipe)
                            } label: {
                                Label("Copy to My Recipes", systemImage: "plus.square.on.square")
                            }
                        }
                }
            } header: {
                Text(group.title)
            } footer: {
                if group == LooksGroup.allCases.last {
                    Text("Argent's own recipes, written in the same settings Fujifilm cameras use so published "
                         + "recipes can be dialled in. The film looks are emulations, not Fujifilm's colour science.")
                }
            }
        }
    }

    private var userSection: some View {
        Section {
            ForEach(model.userRecipes) { recipe in
                LooksRecipeRow(recipe: recipe,
                               isSelected: isSelected(recipe),
                               editSymbol: "slider.horizontal.3",
                               select: { model.selectLook(.recipe(recipe)) },
                               edit: { editing = recipe })
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            model.deleteRecipe(recipe)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            duplicate(recipe)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                    }
                    .contextMenu {
                        Button {
                            editing = recipe
                        } label: {
                            Label("Edit", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            duplicate(recipe)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) {
                            model.deleteRecipe(recipe)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
            Button {
                editing = FilmRecipe(name: "My Recipe")
            } label: {
                Label("New Recipe", systemImage: "plus")
            }
        } header: {
            Text("My Recipes")
        } footer: {
            Text("Start from scratch, or tap the sliders icon on any recipe to make your own version of it.")
        }
    }
}

// MARK: Grouping

/// Built-in recipes grouped by the character of their base film.
private enum LooksGroup: Int, CaseIterable, Identifiable {
    case slide, negative, cinema, monochrome

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .slide: return "Slide & Chrome"
        case .negative: return "Colour Negative"
        case .cinema: return "Cinema"
        case .monochrome: return "Black & White"
        }
    }

    init(for simulation: FilmSimulation) {
        switch simulation {
        case .standard, .vivid, .soft, .classicChrome, .realAce:
            self = .slide
        case .proNegHi, .proNegStd, .classicNeg, .nostalgicNeg:
            self = .negative
        case .cine, .bleachBypass:
            self = .cinema
        case .acros, .acrosYellow, .acrosRed, .acrosGreen, .mono, .monoYellow, .monoRed, .monoGreen, .sepia:
            self = .monochrome
        }
    }
}

// MARK: Recipe row

private struct LooksRecipeRow: View {
    let recipe: FilmRecipe
    let isSelected: Bool
    let editSymbol: String
    let select: () -> Void
    let edit: () -> Void

    private var detail: String {
        recipe.notes.isEmpty ? recipe.simulation.displayName : "\(recipe.simulation.displayName) · \(recipe.notes)"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: select) {
                HStack(spacing: 12) {
                    SheetSwatchStrip(recipe: recipe)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recipe.name)
                            .foregroundStyle(isSelected ? SheetStyle.accent : Color.primary)
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SheetStyle.accent)
                        .opacity(isSelected ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button(action: edit) {
                Image(systemName: editSymbol)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit \(recipe.name)")
        }
    }
}

// MARK: Swatches

/// Six reference colours (skin, red, yellow, foliage, sky, deep blue) rendered through a recipe, so each
/// look shows how it really treats colour.
struct SheetSwatchStrip: View {
    let recipe: FilmRecipe?
    var width: CGFloat = 66
    var height: CGFloat = 30

    var body: some View {
        let colors = SheetSwatches.colors(for: recipe)
        HStack(spacing: 0) {
            ForEach(colors.indices, id: \.self) { index in
                colors[index]
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

@MainActor
enum SheetSwatches {
    private static var cache: [String: [Color]] = [:]

    /// Display-referred sRGB patches.
    private static let patches: [Vec3] = [
        Vec3(0.80, 0.58, 0.47),
        Vec3(0.74, 0.22, 0.20),
        Vec3(0.92, 0.74, 0.26),
        Vec3(0.33, 0.52, 0.24),
        Vec3(0.36, 0.57, 0.83),
        Vec3(0.20, 0.24, 0.52)
    ]

    static func colors(for recipe: FilmRecipe?) -> [Color] {
        guard let recipe else { return patches.map { color($0) } }
        let key = recipe.lutSignature
        if let cached = cache[key] { return cached }
        let renderer = FilmRenderer(recipe: recipe)
        let rendered = patches.map { color(renderer.apply($0)) }
        // Editing a recipe produces a new entry per slider step; keep the cache from growing without bound.
        if cache.count > 400 { cache.removeAll() }
        cache[key] = rendered
        return rendered
    }

    private static func color(_ value: Vec3) -> Color {
        Color(.sRGB, red: value.x, green: value.y, blue: value.z, opacity: 1)
    }
}

// MARK: LUTs

private struct LooksLUTSection: View {
    let model: CameraModel
    @Binding var importing: Bool

    private func isSelected(_ lut: UserLUT) -> Bool {
        if case .userLUT(let current) = model.look { return current.id == lut.id }
        return false
    }

    var body: some View {
        Section {
            ForEach(model.userLUTs) { lut in
                LooksLUTRow(model: model, lut: lut, isSelected: isSelected(lut))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            model.deleteLUT(lut)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
            Button {
                importing = true
            } label: {
                Label("Import .cube LUT…", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("LUTs")
        } footer: {
            Text("A LUT is made for footage in one specific encoding and turns it into a finished Rec.709 picture. "
                 + "Set \"Made for\" to that encoding — an \"Apple Log to Rec.709\" LUT is made for Apple Log. "
                 + "Argent converts whatever you are recording into it before the LUT is applied.")
        }
    }
}

private struct LooksLUTRow: View {
    let model: CameraModel
    let lut: UserLUT
    let isSelected: Bool

    private var input: Binding<ColorEncoding> {
        Binding(get: { lut.input }, set: { model.setLUTInput(lut, input: $0) })
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.selectLook(.userLUT(lut))
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cube")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 66, height: 30)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lut.name)
                            .foregroundStyle(isSelected ? SheetStyle.accent : Color.primary)
                            .lineLimit(1)
                        Text("\(lut.lut.size)³ · made for \(lut.input.displayName)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SheetStyle.accent)
                        .opacity(isSelected ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Menu {
                Picker("Made for", selection: input) {
                    ForEach(ColorEncoding.allCases) { encoding in
                        Text(encoding.displayName).tag(encoding)
                    }
                }
                Button(role: .destructive) {
                    model.deleteLUT(lut)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Options for \(lut.name)")
        }
    }
}

// MARK: Baking

private struct LooksBakeSection: View {
    let model: CameraModel

    private var bake: Binding<Bool> {
        Binding(get: { model.bakeLook }, set: { model.setBakeLook($0) })
    }

    var body: some View {
        Section {
            Toggle("Bake Look into Video", isOn: bake)
                .disabled(model.recordingState != .idle)
        } header: {
            Text("Video")
        } footer: {
            Text("Photos always get the look. For video it is only shown on the monitor unless you bake it in; "
                 + "log and RAW recordings stay clean when this is off.")
        }
    }
}
