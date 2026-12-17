//
//  MealEntity+Extensions.swift
//  MacroTracker
//
//  Created by Gregory Paton on 2/1/26.
//
//  Computed properties and constants for the CoreData-generated
//  MealEntity and CachedMealEntity classes.
//

import CoreData
import Foundation

// MARK: - MealEntity

enum AIProcessingState: String {
    case completed = "completed"
    case pending = "pending"
    case failed = "failed"
}

extension MealEntity {
    var processingState: AIProcessingState {
        get { AIProcessingState(rawValue: aiStatus ?? "completed") ?? .completed }
        set { aiStatus = newValue.rawValue }
    }

    /// Calories computed from macros using Atwater factors: P*4 + C*4 + F*9.
    var totalCalories: Double {
        (totalProtein * 4) + (totalCarbs * 4) + (totalFat * 9)
    }

    /// Allowed portion unit strings displayed in pickers throughout the app.
    static let validUnits = ["", "g", "ml", "oz", "fl oz", "cups", "tbsp", "tsp", "piece", "slice", "serving"]

    /// Maps common unit spellings from AI responses and barcode data
    /// (e.g. "grams", "G", "servings") onto a `validUnits` entry.
    /// Returns `nil` when the unit can't be matched.
    static func normalizeUnit(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        if validUnits.contains(cleaned) { return cleaned }

        switch cleaned {
        case "gram", "grams": return "g"
        case "milliliter", "milliliters", "millilitre", "millilitres": return "ml"
        case "ounce", "ounces": return "oz"
        case "fluid ounce", "fluid ounces", "floz": return "fl oz"
        case "cup": return "cups"
        case "tablespoon", "tablespoons": return "tbsp"
        case "teaspoon", "teaspoons": return "tsp"
        case "pieces": return "piece"
        case "slices": return "slice"
        case "servings", "portion", "portions": return "serving"
        default: return nil
        }
    }
}

// MARK: - CachedMealEntity

extension CachedMealEntity {
    /// Calories computed from stored macros using Atwater factors.
    var calories: Double {
        (protein * 4) + (carbs * 4) + (fat * 9)
    }
}

// MARK: - Standalone Helper

/// Computes calories from individual macro values using Atwater factors.
func caloriesFromMacros(fat: Double, carbohydrates: Double, protein: Double) -> Double {
    (fat * 9) + (carbohydrates * 4) + (protein * 4)
}
