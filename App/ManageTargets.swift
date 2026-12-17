import SwiftUI

struct ManageTargets: View {
    @ObservedObject var model: UsageModel
    @State private var shown: UsageTarget?
    @State private var error: String?
    @State private var pendingRemoval: IndexSet?
    @State private var confirmRemoval = false

    var body: some View {
        List {
            Section {
                ForEach(model.state.targets) { target in
                    Button { shown = target } label: {
                        HStack(spacing: 12) {
                            Circle().fill(target.tint.color).frame(width: 8, height: 8)
                            VStack(alignment: .leading) {
                                Text(target.name).foregroundStyle(.primary)
                                Text(([target.model].filter { !$0.isEmpty } + target.windows.map(\.title)).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("target-\(target.id)")
                }
                .onMove { items, end in applying { try model.move(items, to: end) } }
                .onDelete { pendingRemoval = $0; confirmRemoval = true }
            } footer: {
                Text("The Home Screen widget follows this order. Deleting a provider also deletes its history.")
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
        }
        .navigationTitle("Manage Providers")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    shown = .init(id: UUID().uuidString.lowercased(), name: "", model: "", tint: .orchid, windows: [.primary])
                } label: { Label("Add Provider", systemImage: "plus") }
                .disabled(model.state.targets.count >= UsageState.maxTargets)
                .accessibilityIdentifier("add-target")
            }
        }
        .sheet(item: $shown) { target in TargetEditor(model: model, initial: target) }
        .confirmationDialog("Delete this provider and its history?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let pendingRemoval { applying { try model.remove(pendingRemoval) } }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { self.pendingRemoval = nil }
        }
    }

    private func applying(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}

struct TargetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: UsageModel
    @State private var item: UsageTarget
    @State private var error: String?

    init(model: UsageModel, initial: UsageTarget) {
        self.model = model
        _item = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Display names") {
                    TextField("Provider name", text: $item.name).accessibilityIdentifier("target-name")
                    TextField("Model name (optional)", text: $item.model).accessibilityIdentifier("target-model")
                    Picker("Accent color", selection: $item.tint) {
                        ForEach(UsageTint.allCases) { entry in
                            Label(entry.title, systemImage: "circle.fill").foregroundStyle(entry.color).tag(entry)
                        }
                    }
                }
                Section("Limit windows") {
                    ForEach(LimitWindow.allCases) { window in
                        Toggle(window.title, isOn: Binding(get: { item.windows.contains(window) }, set: { enabled in
                            if enabled {
                                item.windows = LimitWindow.allCases.filter { $0 == window || item.windows.contains($0) }
                            } else { item.windows.removeAll { $0 == window } }
                        }))
                        .disabled(!item.windows.contains(window) && item.windows.count == 2)
                    }
                    Text("Choose up to two windows. Turning a window off deletes its saved history.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Import ID") {
                    Text(item.id).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
            }
            .navigationTitle("Edit Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try model.save(item); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                    .accessibilityIdentifier("save-target")
                }
            }
        }
    }
}
