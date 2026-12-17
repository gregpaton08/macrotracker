//
//  MacroTrackerApp.swift
//  MacroTracker
//
//  Created by Gregory Paton on 1/25/26.
//
//  App entry point. Initializes CoreData persistence and injects
//  the managed object context into the SwiftUI environment.
//  Displays an error screen if the persistent store fails to load.
//

import CoreData
import SwiftUI

@main
struct MacroTrackerApp: App {
    let persistenceController = PersistenceController.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        EnergySource.migrateLegacySettings()
    }

    var body: some Scene {
        WindowGroup {
            if let error = persistenceController.loadError {
                // MARK: - Database Error Screen
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.orange)
                    Text("Unable to Load Data")
                        .font(.title2).bold()
                    Text(
                        "MacroTracker could not open its database. Try restarting the app or freeing up storage."
                    )
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    Text(error.localizedDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
            } else {
                ContentView()
                    .environment(
                        \.managedObjectContext, persistenceController.container.viewContext)
                    .task {
                        purgeOrphanedChatHistories()
                        await HealthSyncService.shared.syncOnOpen()
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        if newPhase == .active {
                            Task { await HealthSyncService.shared.syncOnOpen() }
                        }
                    }
            }
        }
    }

    /// Removes persisted AI chat histories whose meal no longer exists.
    /// (Earlier builds keyed Add Meal chats by a per-session UUID, orphaning
    /// one UserDefaults entry per session.)
    private func purgeOrphanedChatHistories() {
        let context = persistenceController.container.newBackgroundContext()
        context.perform {
            let request = NSFetchRequest<NSDictionary>(entityName: "MealEntity")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["id"]
            let results = (try? context.fetch(request)) ?? []
            let validIDs = Set(results.compactMap { ($0["id"] as? UUID)?.uuidString })

            DispatchQueue.main.async {
                let defaults = UserDefaults.standard
                let prefix = "ai_chat_history_"
                for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                    let contextID = String(key.dropFirst(prefix.count))
                    if contextID != "new_meal" && !validIDs.contains(contextID) {
                        defaults.removeObject(forKey: key)
                    }
                }
            }
        }
    }
}
