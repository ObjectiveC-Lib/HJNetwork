//
//  ExamplePage.swift
//  HJNetworkDemo
//
//  Shared UI of the examples: a short description, a row of actions, an optional progress bar and a
//  log of the callbacks.
//

import SwiftUI
import Observation

@MainActor @Observable
final class ExampleLog {
    private(set) var lines: [String] = []
    /// nil hides the progress bar.
    var progress: Double?

    func add(_ line: String) {
        lines.append("\(Self.time.string(from: Date()))  \(line)")
    }

    func clear() {
        lines.removeAll()
        progress = nil
    }

    /// Callable from any thread (some HJNetwork blocks run on a background queue).
    nonisolated func post(_ line: String) {
        Task { @MainActor in self.add(line) }
    }

    nonisolated func postProgress(_ fraction: Double) {
        Task { @MainActor in self.progress = min(max(fraction, 0), 1) }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

struct ExampleAction: Identifiable {
    let id = UUID()
    let title: String
    var role: ButtonRole?
    let run: () -> Void
}

struct ExamplePage: View {
    let title: String
    let summary: String
    let actions: [ExampleAction]
    let log: ExampleLog

    var body: some View {
        List {
            Section {
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            Section("操作") {
                ForEach(actions) { action in
                    Button(action.title, role: action.role, action: action.run)
                }
                Button("清空日志", role: .destructive) { log.clear() }
            }
            if let progress = log.progress {
                Section("进度") {
                    ProgressView(value: progress) {
                        Text(progress, format: .percent.precision(.fractionLength(0)))
                    }
                }
            }
            Section("回调日志") {
                ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(.footnote, design: .monospaced))
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
