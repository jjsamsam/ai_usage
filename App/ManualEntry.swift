import SwiftUI

struct ManualEntry: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: UsageModel
    let target: UsageTarget
    @State private var observed = Date()
    @State private var window: LimitWindow
    @State private var remaining = ""
    @State private var hasReset = false
    @State private var reset = Date().addingTimeInterval(3600)
    @State private var error: String?

    init(model: UsageModel, target: UsageTarget) {
        self.model = model
        self.target = target
        _window = State(initialValue: target.windows.first ?? .primary)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    if target.id == "antigravity", let label = model.state.activeSourceLabel(target: target.id, at: observed) {
                        Text("Group: " + label).font(.footnote)
                    }
                    Picker("Limit window", selection: $window) {
                        ForEach(target.windows) { Text($0.title).tag($0) }
                    }
                    HStack {
                        Text("Percent remaining")
                        TextField("0–100", text: $remaining)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Percent remaining")
                            .accessibilityIdentifier("remaining-percent")
                        Text("%")
                    }
                    DatePicker("Time checked", selection: $observed, in: ...Date())
                }
                Section("Reset") {
                    Toggle("I know the reset time", isOn: $hasReset)
                    if hasReset { DatePicker("Reset time", selection: $reset, in: observed...) }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
            }
            .navigationTitle(target.name + " Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Reading") { save() }.accessibilityIdentifier("save-reading")
                }
            }
        }
    }

    private func save() {
        let numeric = remaining.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(numeric) else {
            error = UsageError.invalidObservation.errorDescription
            return
        }
        do {
            let label = target.id == "antigravity" ? model.state.activeSourceLabel(target: target.id, at: observed) : nil
            try model.record([.init(targetID: target.id, windowID: window,
                                    observedAt: observed, remainingPercent: value, resetAt: hasReset ? reset : nil, sourceLabel: label)], now: .now)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
