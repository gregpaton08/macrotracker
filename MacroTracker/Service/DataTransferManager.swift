//
//  DataTransferManager.swift
//  MacroTracker
//
//  Created by Gregory Paton on 2/8/26.
//
//  JSON export/import for backup & restore.
//  Exports all MealEntity rows, CachedMealEntity templates, and saved
//  HealthKit data (DailyEnergyEntity, WorkoutEntity) into a single versioned
//  JSON file. Imports de-duplicate meals and workouts by UUID and daily
//  energy by date.
//

import CoreData
import Foundation
import SwiftUI

// MARK: - JSON Export Models

/// Top-level envelope for a MacroTracker data export file.
struct AppDataExport: Codable {
    let version: Int
    let exportedAt: Date
    let meals: [MealExport]
    let savedTemplates: [SavedTemplateExport]
    // Added in version 2; optional so version 1 backups still decode.
    let dailyEnergy: [DailyEnergyExport]?
    let workouts: [WorkoutExport]?
}

/// One day of HealthKit energy totals serialized for export.
struct DailyEnergyExport: Codable {
    let date: Date
    let activeKcal: Double
    let basalKcal: Double
}

/// A HealthKit workout serialized for export.
struct WorkoutExport: Codable {
    let id: UUID
    /// Raw `HKWorkoutActivityType` value.
    let activityType: Int64
    let startDate: Date
    let endDate: Date
    let duration: Double
    let kcal: Double
}

/// A single logged meal serialized for export.
struct MealExport: Codable {
    let id: UUID?
    let timestamp: Date
    let summary: String
    let protein: Double
    let carbs: Double
    let fat: Double
    let portion: Double
    let unit: String
}

/// A saved meal template (CachedMealEntity) serialized for export.
struct SavedTemplateExport: Codable {
    let name: String
    let protein: Double
    let carbs: Double
    let fat: Double
    let portion: String
    let unit: String
    let lastUsed: Date?
}

// MARK: - Manager

class DataTransferManager: ObservableObject {
    static let shared = DataTransferManager()
    private let context = PersistenceController.shared.container.viewContext

    // MARK: - Export

    /// Serializes all meals and saved templates to a pretty-printed JSON file
    /// in the temporary directory. Returns the file URL for sharing, or `nil` on failure.
    func generateJSON() -> URL? {
        // 1. Fetch All Logged Meals
        let mealRequest: NSFetchRequest<MealEntity> = MealEntity.fetchRequest()
        let meals = (try? context.fetch(mealRequest)) ?? []

        let mealExports = meals.map { meal in
            MealExport(
                id: meal.id,
                timestamp: meal.timestamp ?? Date(),
                summary: meal.summary ?? "Unknown",
                protein: meal.totalProtein,
                carbs: meal.totalCarbs,
                fat: meal.totalFat,
                portion: meal.portion,
                unit: meal.portionUnit ?? "g"
            )
        }

        // 2. Fetch All Saved Templates
        let cacheRequest: NSFetchRequest<CachedMealEntity> =
            CachedMealEntity.fetchRequest()
        let templates = (try? context.fetch(cacheRequest)) ?? []

        let templateExports = templates.map { temp in
            SavedTemplateExport(
                name: temp.name ?? "Unknown",
                protein: temp.protein,
                carbs: temp.carbs,
                fat: temp.fat,
                portion: temp.portionSize ?? "100",
                unit: temp.unit ?? "g",
                lastUsed: temp.lastUsed
            )
        }

        // 3. Fetch Saved HealthKit Data
        let energyRequest: NSFetchRequest<DailyEnergyEntity> = DailyEnergyEntity.fetchRequest()
        energyRequest.sortDescriptors = [NSSortDescriptor(keyPath: \DailyEnergyEntity.date, ascending: true)]
        let energyExports = ((try? context.fetch(energyRequest)) ?? []).compactMap { row in
            row.date.map {
                DailyEnergyExport(date: $0, activeKcal: row.activeKcal, basalKcal: row.basalKcal)
            }
        }

        let workoutRequest: NSFetchRequest<WorkoutEntity> = WorkoutEntity.fetchRequest()
        workoutRequest.sortDescriptors = [NSSortDescriptor(keyPath: \WorkoutEntity.startDate, ascending: true)]
        let workoutExports = ((try? context.fetch(workoutRequest)) ?? []).compactMap { workout -> WorkoutExport? in
            guard let id = workout.id, let start = workout.startDate, let end = workout.endDate else {
                return nil
            }
            return WorkoutExport(
                id: id, activityType: workout.activityType, startDate: start, endDate: end,
                duration: workout.duration, kcal: workout.kcal)
        }

        // 4. Encode to JSON
        let exportData = AppDataExport(
            version: 2,
            exportedAt: Date(),
            meals: mealExports,
            savedTemplates: templateExports,
            dailyEnergy: energyExports,
            workouts: workoutExports
        )

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(exportData)

            // 5. Save to Temporary File
            let fileName =
                "MacroTracker_Backup_\(Int(Date().timeIntervalSince1970)).json"
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(fileName)
            try data.write(to: tempURL)
            return tempURL
        } catch {
            print("Export Failed: \(error)")
            return nil
        }
    }

    // MARK: - Import

    /// Reads a MacroTracker JSON backup file and imports its contents.
    ///
    /// - Meals are de-duplicated by UUID — existing meals are skipped.
    /// - Templates are upserted via `MealCacheManager.cacheMeal`.
    /// - Returns the number of **new** meals imported.
    func importJSON(from url: URL) async throws -> Int {
        // 1. Read & Decode
        // (Security scoped resource access is handled by the View modifier usually, but good practice to check)
        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let importData = try decoder.decode(AppDataExport.self, from: data)
        var count = 0

        // 2. Perform Import on Background Context to avoid freezing UI
        try await context.perform {
            // A. Import Meals (Check for duplicates by ID)
            for item in importData.meals {
                if !self.mealExists(id: item.id) {
                    let newMeal = MealEntity(context: self.context)
                    newMeal.id = item.id ?? UUID()
                    newMeal.timestamp = item.timestamp
                    newMeal.summary = item.summary
                    newMeal.totalProtein = item.protein
                    newMeal.totalCarbs = item.carbs
                    newMeal.totalFat = item.fat
                    newMeal.portion = item.portion
                    newMeal.portionUnit = item.unit
                    count += 1
                }
            }

            // B. Import Daily Energy (fill days not already stored; HealthKit
            //    refreshes overwrite these later anyway)
            for item in importData.dailyEnergy ?? [] {
                let day = Calendar.current.startOfDay(for: item.date)
                let fetch: NSFetchRequest<DailyEnergyEntity> = DailyEnergyEntity.fetchRequest()
                fetch.predicate = NSPredicate(format: "date == %@", day as NSDate)
                fetch.fetchLimit = 1
                if (try? self.context.count(for: fetch)) ?? 0 == 0 {
                    let row = DailyEnergyEntity(context: self.context)
                    row.date = day
                    row.activeKcal = item.activeKcal
                    row.basalKcal = item.basalKcal
                }
            }

            // C. Import Workouts (de-duplicated by HealthKit UUID)
            for item in importData.workouts ?? [] {
                let fetch: NSFetchRequest<WorkoutEntity> = WorkoutEntity.fetchRequest()
                fetch.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)
                fetch.fetchLimit = 1
                if (try? self.context.count(for: fetch)) ?? 0 == 0 {
                    let workout = WorkoutEntity(context: self.context)
                    workout.id = item.id
                    workout.activityType = item.activityType
                    workout.startDate = item.startDate
                    workout.endDate = item.endDate
                    workout.duration = item.duration
                    workout.kcal = item.kcal
                }
            }

            // D. Save
            if self.context.hasChanges {
                try self.context.save()
            }
        }

        // E. Import Templates (on MainActor for CoreData thread safety)
        await MainActor.run {
            for item in importData.savedTemplates {
                MealCacheManager.shared.cacheMeal(
                    name: item.name,
                    p: item.protein,
                    f: item.fat,
                    c: item.carbs,
                    portion: item.portion,
                    unit: item.unit
                )
            }
        }

        return count
    }

    /// Returns `true` if a MealEntity with the given UUID already exists in the store.
    private func mealExists(id: UUID?) -> Bool {
        guard let id = id else { return false }
        let fetch: NSFetchRequest<MealEntity> = MealEntity.fetchRequest()
        fetch.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        fetch.fetchLimit = 1
        return (try? context.count(for: fetch)) ?? 0 > 0
    }
}
