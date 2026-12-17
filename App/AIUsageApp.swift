import SwiftUI
import UniformTypeIdentifiers

@main
struct AIUsageApp: App {
    @StateObject private var model = UsageModel()
    @Environment(\.scenePhase) private var scene

    var body: some Scene {
        WindowGroup {
            UsageHome(model: model)
                .preferredColorScheme(.dark)
                .onChange(of: scene, initial: true) { _, phase in
                    model.setForeground(phase == .active)
                }
        }
    }
}

private struct UsageHome: View {
    @ObservedObject var model: UsageModel
    @State private var recording: UsageTarget?
    @State private var picker: PickerMode?
    @State private var chartWindow = LimitWindow.fiveHour
    private enum PickerMode: Identifiable {
        case connect, importOnce
        var id: String { self == .connect ? "connect" : "once" }
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                // Manual entry and sync can redraw between ticks; use the actual render time.
                let now = Date.now
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        heading(at: now)
                        if let issue = model.storageIssue {
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(UsageTint.amber.color)
                        }
                        if model.state.targets.isEmpty {
                            ContentUnavailableView("No providers added", systemImage: "gauge.with.dots.needle.67percent",
                                                   description: Text("Add a provider or model in Manage Providers."))
                        }
                        ForEach(model.state.targets) { target in
                            VStack(alignment: .leading, spacing: 0) {
                                TargetCard(target: target, state: model.state, now: now)
                                Button {
                                    recording = target
                                } label: {
                                    Label("Log Manually", systemImage: "square.and.pencil")
                                        .font(.footnote.weight(.semibold))
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .padding(.top, 8)
                                }
                                .accessibilityIdentifier("manual-\(target.id)")
                                .tint(target.tint.color)
                            }
                        }
                        if !model.state.targets.isEmpty { chart(at: now) }
                        sources
                    }
                    .padding(17)
                }
                .refreshable { model.requestRefresh() }
                .background(UsageColors.canvas.ignoresSafeArea())
            }
            .navigationTitle("AI Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                NavigationLink { ManageTargets(model: model) } label: { Label("Manage Providers", systemImage: "slider.horizontal.3") }
                    .accessibilityIdentifier("manage-targets")
            }
            .sheet(item: $recording) { target in ManualEntry(model: model, target: target) }
            .sheet(item: $picker) { mode in
                SourcePicker(types: mode == .connect ? [.folder, .json] : [.json]) { url in
                    picker = nil
                    if let url { mode == .connect ? model.connect(url) : model.importOnce(url) }
                }
                .ignoresSafeArea()
            }
        }
        .tint(UsageTint.mint.color)
    }

    func heading(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "waveform.path").foregroundStyle(UsageTint.mint.color)
                Text("Usage Monitor").font(.title2.bold())
            }
            let last = model.state.lastUpdate(at: now)
            if let last {
                Text("Last checked: \(last.formatted(.dateTime.month().day().hour().minute()))")
                    .accessibilityIdentifier("latest-observation")
            } else {
                Text("No readings recorded yet.").accessibilityIdentifier("no-observation")
            }
            if let message = model.refreshMessage {
                Text(message).font(.footnote).foregroundStyle(UsageColors.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("refresh-status")
            }
            if !model.state.targets.isEmpty { RingLegend() }
        }
        .foregroundStyle(.white)
    }

    func chart(at now: Date) -> some View {
        let series = model.state.targets.filter { $0.windows.contains(chartWindow) }.map { target in
            (target, chartWindow, UsageChart.points(state: model.state, target: target, window: chartWindow, now: now))
        }
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Chart window", selection: $chartWindow) {
                ForEach(LimitWindow.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            TodayChart(traces: series)
            Text("Shows the latest reading each hour. Hours without a reading stay blank.")
                .font(.caption2).foregroundStyle(UsageColors.quiet)
        }
        .padding(14).background(UsageColors.panel, in: RoundedRectangle(cornerRadius: 19))
    }

    var sources: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Data Connection", systemImage: "link").font(.headline)
            Text("Opening the app reads the connected file. With a folder connected, tap Refresh or pull down to request fresh usage from your Mac.")
                .foregroundStyle(UsageColors.quiet).font(.footnote)
            if let name = model.connectionName {
                Text("Connected: \(name)").font(.caption).lineLimit(1)
                if let at = model.lastFileRead {
                    Text("Last file read: \(at.formatted(.dateTime.month().day().hour().minute()))")
                        .font(.caption2).foregroundStyle(UsageColors.quiet)
                }
                HStack {
                    Button("Refresh") { model.requestRefresh() }
                        .disabled(model.refreshing || model.refreshIOBusy)
                        .accessibilityIdentifier("refresh-usage")
                    Spacer()
                    Button("Disconnect", role: .destructive) { model.disconnect() }
                }
                .font(.footnote.weight(.semibold))
            }
            HStack(spacing: 14) {
                Button("Connect Folder or File") { picker = .connect }.accessibilityIdentifier("connect-file")
                Button("Import Once") { picker = .importOnce }.accessibilityIdentifier("import-once")
            }
            .font(.footnote.weight(.semibold))
            .disabled(model.reading || model.refreshing)
            if model.reading || model.refreshing {
                ProgressView().accessibilityLabel(model.refreshing ? "Waiting for your Mac" : "Importing")
            }
            if let message = model.refreshMessage {
                Text(message).font(.caption).foregroundStyle(UsageColors.quiet)
            }
            if let message = model.connectionMessage {
                Text(message).font(.caption).foregroundStyle(UsageColors.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(UsageColors.panel, in: RoundedRectangle(cornerRadius: 19))
    }
}

private struct SourcePicker: UIViewControllerRepresentable {
    let types: [UTType]
    let didPick: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(didPick: didPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let didPick: (URL?) -> Void
        init(didPick: @escaping (URL?) -> Void) { self.didPick = didPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { didPick(urls.first) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { didPick(nil) }
    }
}
