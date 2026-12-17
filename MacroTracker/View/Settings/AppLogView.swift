//
//  AppLogView.swift
//  MacroTracker
//
//  Diagnostic log viewer reachable from Settings > Advanced.
//  Shows AI/network errors newest-first with share and clear actions.
//

import SwiftUI

struct AppLogView: View {
    @ObservedObject private var log = AppLog.shared
    @State private var showClearConfirmation = false

    var body: some View {
        Group {
            if log.entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 40))
                        .foregroundColor(Theme.good)
                    Text("No errors logged")
                        .font(.headline)
                    Text("AI analysis and network errors will appear here.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            } else {
                List {
                    ForEach(log.entries.reversed()) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(color(for: entry.level))
                                    .frame(width: 8, height: 8)
                                Text(entry.category)
                                    .font(.caption).bold()
                                Spacer()
                                Text(entry.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Text(entry.message)
                                .font(.caption)
                                .foregroundColor(.primary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Error Log")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !log.entries.isEmpty {
                    ShareLink(item: log.exportText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .confirmationDialog(
            "Clear all log entries?", isPresented: $showClearConfirmation, titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) { log.clear() }
        }
    }

    private func color(for level: AppLogEntry.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .warning: return .orange
        case .error: return Theme.over
        }
    }
}
