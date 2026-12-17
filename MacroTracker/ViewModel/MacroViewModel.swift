//
//  MacroViewModel.swift
//  MacroTracker
//
//  Central orchestrator for meal logging.
//  Coordinates Gemini API calls, macro calculation, nutrition-label
//  scanning, and CoreData writes.
//

import CoreData
import OSLog
import SwiftUI
import UIKit

@MainActor
class MacroViewModel: ObservableObject {
    let context: NSManagedObjectContext
    private let logger = Logger(subsystem: "com.macrotracker", category: "ViewModel")

    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var showError = false

    private var geminiClient: GeminiClient?

    init(context: NSManagedObjectContext) {
        self.context = context
        setupClient()
    }

    /// (Re)creates the Gemini client from the current UserDefaults API key.
    /// Called on init and before each API request so key changes take effect immediately.
    private func setupClient() {
        let defaults = UserDefaults.standard
        guard let googleKey = defaults.string(forKey: "google_api_key"), !googleKey.isEmpty else {
            return
        }
        let model = defaults.string(forKey: "gemini_model") ?? "gemini-2.0-flash"
        self.geminiClient = GeminiClient(apiKey: googleKey, model: model)
    }

    // MARK: - AI Macro Analysis

    /// Sends a food description to Gemini and returns estimated macros in one round-trip.
    func calculateMacros(description: String) async -> (p: Double, c: Double, f: Double, k: Double)? {
        setupClient()

        guard let gemini = geminiClient else {
            errorMessage = "Google API Key missing. Please check Settings."
            showError = true
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        do {
            // SINGLE CALL - Much faster
            let result = try await gemini.analyzeFood(userText: description)

            return (
                result.total_protein,
                result.total_carbs,
                result.total_fat,
                result.total_calories
            )

        } catch is CancellationError {
            return nil
        } catch {
            AppLog.shared.error("AI Analysis", "\"\(description.prefix(80))\" failed: \(error.localizedDescription)")
            errorMessage = "Could not analyze food. Please try again. \(error.localizedDescription)"
            showError = true
            return nil
        }
    }

    /// Sends a free-text meal description to Gemini and returns the full
    /// `AIAnalysisResult`, including the per-item breakdown used by `DescribeMealView`.
    /// Pass `presentAlert: false` when the caller shows the error inline
    /// (e.g. as a chat bubble) instead of via the global alert.
    func analyzeDescription(text: String, presentAlert: Bool = true) async -> AIAnalysisResult? {
        setupClient()

        guard let gemini = geminiClient else {
            errorMessage = "Google API Key missing. Please check Settings."
            showError = presentAlert
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        do {
            return try await gemini.analyzeFood(userText: text)
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.shared.error("AI Analysis", "\"\(text.prefix(80))\" failed: \(error.localizedDescription)")
            errorMessage = "Could not analyze food. \(error.localizedDescription)"
            showError = presentAlert
            return nil
        }
    }

    // MARK: - Nutrition Label Scanning

    /// Sends a photo of a nutrition facts label to Gemini Vision and returns
    /// the extracted macro values. Returns `nil` on failure (error is shown via alert).
    func scanNutritionLabel(image: UIImage) async -> ParsedNutritionLabel? {
        setupClient()

        guard let gemini = geminiClient else {
            errorMessage = "Gemini API Key missing. Please add it in Settings."
            showError = true
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        do {
            return try await gemini.parseNutritionLabel(image: image)
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.shared.error("Label Scan", "Failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
            showError = true
            return nil
        }
    }

    // MARK: - Recipe Scanning

    /// Sends a photo of a cookbook recipe to Gemini Vision and returns
    /// estimated per-serving macros. Returns `nil` on failure (error is shown via alert).
    func scanRecipe(image: UIImage) async -> ParsedNutritionLabel? {
        setupClient()

        guard let gemini = geminiClient else {
            errorMessage = "Gemini API Key missing. Please add it in Settings."
            showError = true
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        do {
            return try await gemini.parseRecipe(image: image)
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.shared.error("Recipe Scan", "Failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
            showError = true
            return nil
        }
    }

    // MARK: - Persistence

    /// Creates and saves a new `MealEntity`. Returns `true` on success.
    /// The timestamp combines the target `date` with the current wall-clock time.
    @discardableResult
    func saveMeal(
        description: String, p: Double, f: Double, c: Double, portion: Double, portionUnit: String,
        date: Date
    ) -> Bool {
        let newMeal = MealEntity(context: context)
        newMeal.id = UUID()
        newMeal.timestamp = combineDate(date, withTime: Date())
        newMeal.summary = description
        newMeal.totalProtein = p
        newMeal.totalFat = f
        newMeal.totalCarbs = c
        newMeal.portion = portion
        newMeal.portionUnit = portionUnit

        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            AppLog.shared.error("Persistence", "Failed to save meal: \(error.localizedDescription)")
            errorMessage = "Failed to save meal. \(error.localizedDescription)"
            showError = true
            return false
        }
    }

    /// Merges the year/month/day from `date` with the hour/minute/second from `time`.
    private func combineDate(_ date: Date, withTime time: Date) -> Date {
        let calendar = Calendar.current
        let dateComponents = calendar.dateComponents([.year, .month, .day], from: date)
        let timeComponents = calendar.dateComponents([.hour, .minute, .second], from: time)
        return calendar.date(
            from: DateComponents(
                year: dateComponents.year, month: dateComponents.month, day: dateComponents.day,
                hour: timeComponents.hour, minute: timeComponents.minute,
                second: timeComponents.second))
            ?? date
    }

    // MARK: - Background Analysis

    /// Fetches macros without triggering the global isLoading or showError UI overlays.
    /// Retries once on transient failure. Returns the macros or the failure reason.
    private func fetchMacrosQuietly(description: String) async
        -> Result<(p: Double, c: Double, f: Double, k: Double), Error>
    {
        setupClient()
        guard let gemini = geminiClient else {
            return .failure(URLError(
                .userAuthenticationRequired,
                userInfo: [NSLocalizedDescriptionKey: "Google API Key missing. Add it in Settings."]))
        }

        var lastError: Error = URLError(.unknown)
        for attempt in 1...2 {
            do {
                let result = try await gemini.analyzeFood(userText: description)
                return .success((result.total_protein, result.total_carbs, result.total_fat, result.total_calories))
            } catch is CancellationError {
                return .failure(CancellationError())
            } catch {
                lastError = error
                if attempt == 1 {
                    AppLog.shared.warning(
                        "Background Analysis",
                        "\"\(description.prefix(80))\" attempt 1 failed, retrying: \(error.localizedDescription)")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        return .failure(lastError)
    }

    /// Applies a background-analysis result to the saved meal on the main thread
    /// and records the outcome in the app log.
    private func finishBackgroundAnalysis(
        objectID: NSManagedObjectID,
        result: Result<(p: Double, c: Double, f: Double, k: Double), Error>,
        cacheAs: (name: String, portion: String, unit: String)?
    ) async {
        await MainActor.run {
            // Re-fetch the object on the main thread
            guard let savedMeal = try? self.context.existingObject(with: objectID) as? MealEntity else { return }

            switch result {
            case .success(let res):
                savedMeal.totalProtein = res.p
                savedMeal.totalCarbs = res.c
                savedMeal.totalFat = res.f
                savedMeal.processingState = .completed
                AppLog.shared.setMealError(nil, forMealID: savedMeal.id)
                AppLog.shared.info(
                    "Background Analysis",
                    "\"\(savedMeal.summary?.prefix(80) ?? "Meal")\" completed: P\(Int(res.p)) C\(Int(res.c)) F\(Int(res.f))")

                if let cache = cacheAs {
                    MealCacheManager.shared.cacheMeal(
                        name: cache.name, p: res.p, f: res.f, c: res.c,
                        portion: cache.portion, unit: cache.unit
                    )
                }
            case .failure(let error):
                savedMeal.processingState = .failed
                let reason = error.localizedDescription
                AppLog.shared.setMealError(reason, forMealID: savedMeal.id)
                AppLog.shared.error(
                    "Background Analysis",
                    "\"\(savedMeal.summary?.prefix(80) ?? "Meal")\" failed: \(reason)")
            }
            try? self.context.save()
        }
    }

    /// Immediately saves a placeholder meal and spawns a detached task to fetch macros.
    func saveAndAnalyzeInBackground(description: String, portion: String, unit: String, date: Date) {
        let newMeal = MealEntity(context: context)
        newMeal.id = UUID()
        newMeal.timestamp = combineDate(date, withTime: Date())
        newMeal.summary = description
        newMeal.portion = Double(portion) ?? 0
        newMeal.portionUnit = unit
        newMeal.processingState = .pending // Flag it as loading

        try? context.save()

        let objectID = newMeal.objectID // Thread-safe reference for the background task
        let query = portion.isEmpty ? description : "\(portion) \(unit) \(description)"

        Task {
            let result = await self.fetchMacrosQuietly(description: query)
            await self.finishBackgroundAnalysis(
                objectID: objectID,
                result: result,
                cacheAs: (name: description, portion: portion, unit: unit)
            )
        }
    }

    /// Retries a failed background analysis.
    func retryAnalysis(for meal: MealEntity) {
        guard let summary = meal.summary else { return }
        meal.processingState = .pending
        try? context.save()

        let portion = meal.portion > 0 ? String(meal.portion) : ""
        let unit = meal.portionUnit ?? ""
        let query = portion.isEmpty ? summary : "\(portion) \(unit) \(summary)"
        let objectID = meal.objectID

        Task {
            let result = await self.fetchMacrosQuietly(description: query)
            await self.finishBackgroundAnalysis(objectID: objectID, result: result, cacheAs: nil)
        }
    }
}
