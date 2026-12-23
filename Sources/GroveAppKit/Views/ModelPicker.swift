// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// The list every model and effort picker draws from: Claude Code's own when an account's
/// folder has one (`ModelCatalog.load`). Read when a picker appears, never on a timer.
@MainActor
final class ModelCatalogSource: ObservableObject {
    static let shared = ModelCatalogSource()

    @Published private(set) var catalog = ModelCatalog.builtIn
    private var readAt = Date.distantPast

    /// Several pickers appear at once, and the file changes about once an hour.
    static let readEvery: TimeInterval = 60

    func refresh(accounts: [AccountConfig], now: Date = Date()) async {
        guard now.timeIntervalSince(readAt) >= Self.readEvery else { return }
        readAt = now
        let dirs = accounts.flatMap(\.allConfigDirs).map(expandTilde)
        let read = await Task.detached(priority: .userInitiated) {
            ModelCatalog.load(configDirs: dirs, installed: ClaudeService.installedVersion())
        }.value
        if read != catalog { catalog = read }
    }
}

/// The model a launch uses: "(default)", Claude Code's aliases with what they stand for
/// now, a version by its name, or any other id typed in ("Other…"). A value the lists do not
/// know — typed earlier, or written by another build — is shown as it is rather than as a
/// blank picker.
public struct ModelPicker: View {
    @ObservedObject private var source = ModelCatalogSource.shared
    @Binding var model: String?
    /// Whose folders Claude Code's list is looked for in.
    let accounts: [AccountConfig]
    var size: ControlSize = .regular
    /// Under a saved default: a line when its family has a newer model. The saved one stays
    /// until the button is pressed.
    var offersNewer = false
    /// The side that line sits on: under the picker, whichever way the row it is in sets it.
    var alignment = HorizontalAlignment.leading
    @State private var typing = false
    @State private var typed = ""

    private enum Choice: Hashable {
        case automatic
        case id(String)
        case other
    }

    public init(model: Binding<String?>, accounts: [AccountConfig], size: ControlSize = .regular,
                offersNewer: Bool = false, alignment: HorizontalAlignment = .leading) {
        _model = model
        self.accounts = accounts
        self.size = size
        self.offersNewer = offersNewer
        self.alignment = alignment
    }

    public var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            if typing {
                // Under the picker where a page has no room for both beside a row's label.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { picker; idField }
                    VStack(alignment: alignment, spacing: 4) { picker; idField }
                }
            } else {
                picker
            }
            if offersNewer, let newer = model.flatMap(source.catalog.newer(than:)) {
                HStack(spacing: 6) {
                    Text("\(newer.name) is available").font(.caption).foregroundStyle(.secondary)
                    Button("Use it") { model = newer.id }.buttonStyle(.plain).font(.caption).foregroundStyle(.tint)
                }
            }
        }
        .task { await source.refresh(accounts: accounts) }
    }

    /// Capped: a typed id is as long as its author likes.
    private var picker: some View {
        let catalog = source.catalog
        return CappedPicker(text: typing ? "Other…" : model.map(catalog.label) ?? "(default)", selection: choice) {
            Text("(default)").tag(Choice.automatic)
            Section("Latest of each") {
                ForEach(catalog.aliases, id: \.name) { Text(catalog.label($0.name)).tag(Choice.id($0.name)) }
            }
            Section("A specific version") {
                ForEach(catalog.models, id: \.id) { Text($0.name).tag(Choice.id($0.id)) }
            }
            if let model, catalog.isCustom(model) {
                Text(catalog.label(model)).tag(Choice.id(model))
            }
            Divider()
            Text("Other…").tag(Choice.other)
        }
        .controlSize(size)
    }

    private var idField: some View {
        HStack(spacing: 6) {
            TextField("model id", text: $typed)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .controlSize(size)
                .frame(width: 150)
                .onSubmit(commit)
            Button("Use", action: commit)
                .controlSize(size)
                .disabled(ModelCatalog.customID(typed) == nil)
        }
    }

    private var choice: Binding<Choice> {
        Binding(
            get: { typing ? .other : (model.map(Choice.id) ?? .automatic) },
            set: { picked in
                switch picked {
                case .automatic: typing = false; model = nil
                case .id(let id): typing = false; model = id
                case .other: typed = model ?? ""; typing = true
                }
            })
    }

    private func commit() {
        guard let id = ModelCatalog.customID(typed) else { return }
        model = id
        typing = false
    }

    /// As it is after "Other…", for a picture or a measurement of it.
    func typingAnID() -> Self {
        var copy = self
        copy._typing = State(initialValue: true)
        return copy
    }
}

/// The effort beside a `ModelPicker`: the levels its model takes, with the one the model
/// starts at named in the default. A saved level the model does not take stays listed (Claude
/// Code runs it as the next one below), so a model without any still has the picker until the
/// saved one is cleared.
public struct EffortPicker: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @ObservedObject private var source = ModelCatalogSource.shared
    @Binding var effort: String?
    /// The `ModelPicker`'s value; nil, or one no list knows, offers every level.
    let model: String?
    var size: ControlSize = .regular

    public init(effort: Binding<String?>, model: String?, size: ControlSize = .regular) {
        _effort = effort
        self.model = model
        self.size = size
    }

    public var body: some View {
        let known = model.flatMap(source.catalog.model)
        let levels = Self.levels(known, saved: effort)
        if let known, levels.isEmpty {
            Text("\(known.name) has no effort setting").font(.caption).foregroundStyle(.secondary)
        } else if isSnapshotRender {
            SnapshotPickerLookalike(text: effort ?? Self.automatic(known), monospaced: false)
        } else {
            Picker("", selection: $effort) {
                Text(Self.automatic(known)).tag(String?.none)
                ForEach(levels, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .pickerStyle(.menu).labelsHidden().controlSize(size).fixedSize()
        }
    }

    static func automatic(_ model: ModelCatalog.Model?) -> String {
        model?.defaultEffort.map { "(default: \($0))" } ?? "(default)"
    }

    static func levels(_ model: ModelCatalog.Model?, saved: String?) -> [String] {
        let levels = model?.efforts ?? ClaudeService.effortLevels
        return saved.map { levels.contains($0) ? levels : levels + [$0] } ?? levels
    }
}
