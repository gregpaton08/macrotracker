//
//  GeminiModels.swift
//  MacroTracker
//
//  Created by Gregory Paton on 2/5/26.
//
//  Codable models for the Google Gemini API.
//  Supports both text-only and multimodal (image) requests.
//

import Foundation

// MARK: - Request

/// Wraps the body sent to the Gemini `generateContent` endpoint.
struct GeminiRequest: Codable {
    struct Content: Codable { var parts: [Part] }

    /// A single content part — either text, inline image data, or both.
    struct Part: Codable {
        var text: String?
        var inlineData: InlineData?
    }

    /// Base64-encoded binary payload for multimodal requests (e.g. JPEG photo).
    struct InlineData: Codable {
        let mimeType: String
        let data: String  // base64-encoded
    }

    struct GenerationConfig: Codable { var response_mime_type: String }

    let contents: [Content]
    let generationConfig: GenerationConfig
}

// MARK: - Response

/// Thin wrapper around the Gemini API response.
/// Fields are optional because Gemini omits them for safety blocks,
/// non-text parts, and truncated responses.
struct GeminiResponse: Codable {
    struct Candidate: Codable {
        var content: Content?
        var finishReason: String?
    }
    struct Content: Codable { var parts: [Part]? }
    struct Part: Codable { var text: String? }
    struct PromptFeedback: Codable { var blockReason: String? }

    let candidates: [Candidate]?
    let promptFeedback: PromptFeedback?

    /// The first text payload found in the first candidate, if any.
    var firstText: String? {
        candidates?.first?.content?.parts?.compactMap(\.text).first
    }
}

// MARK: - Direct AI Analysis Result

/// One-shot macro analysis returned by `GeminiClient.analyzeFood`.
///
/// Decoding is deliberately tolerant: Gemini sometimes returns numbers as
/// strings (or vice versa), omits `items`, or returns `null` for fields the
/// prompt marks optional. A strict decode of any of those used to fail the
/// whole analysis, which was the main cause of "AI fill" errors.
struct AIAnalysisResult: Codable {
    let summary: String
    let total_calories: Double
    let total_protein: Double
    let total_carbs: Double
    let total_fat: Double

    /// Numeric portion string (e.g. `"200"`) when unambiguously stated in the input; otherwise `nil`.
    let portion_size: String?
    /// Unit for `portion_size` (e.g. `"g"`, `"oz"`, `"serving"`); otherwise `nil`.
    let portion_unit: String?

    /// Optional breakdown for transparency.
    let items: [FoodItem]

    struct FoodItem: Codable {
        let name: String
        let estimated_calories: Double

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? container.decode(String.self, forKey: .name)) ?? "Item"
            estimated_calories = container.flexibleDouble(forKey: .estimated_calories) ?? 0
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = (try? container.decode(String.self, forKey: .summary)) ?? "Meal"
        total_protein = container.flexibleDouble(forKey: .total_protein) ?? 0
        total_carbs = container.flexibleDouble(forKey: .total_carbs) ?? 0
        total_fat = container.flexibleDouble(forKey: .total_fat) ?? 0
        total_calories = container.flexibleDouble(forKey: .total_calories)
            ?? caloriesFromMacros(fat: total_fat, carbohydrates: total_carbs, protein: total_protein)
        portion_size = container.flexibleNumericString(forKey: .portion_size)
        portion_unit = MealEntity.normalizeUnit(try? container.decode(String.self, forKey: .portion_unit))
        items = (try? container.decode([FoodItem].self, forKey: .items)) ?? []
    }
}

// MARK: - Flexible Decoding Helpers

extension KeyedDecodingContainer {
    /// Decodes a value that may arrive as a JSON number or a numeric string.
    func flexibleDouble(forKey key: Key) -> Double? {
        if let d = try? decode(Double.self, forKey: key) { return d }
        if let s = try? decode(String.self, forKey: key) { return Double(s) }
        return nil
    }

    /// Decodes a value that may arrive as a string or a JSON number, returning a numeric string.
    func flexibleNumericString(forKey key: Key) -> String? {
        if let s = try? decode(String.self, forKey: key) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let d = try? decode(Double.self, forKey: key) {
            return d.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(d))
                : String(format: "%.1f", d)
        }
        return nil
    }
}

// MARK: - Nutrition Label Scan Result

/// Structured data extracted from a photographed nutrition facts label.
/// All macro fields default to `0` if not visible on the label.
/// TODO: change name. Also used for parsing recipes now.
struct ParsedNutritionLabel: Codable {
    let description: String?  // Food name from the label, if visible
    let serving_size: String?  // Numeric value, e.g. "28"
    let serving_unit: String?  // Unit, e.g. "g", "ml", "oz"
    let calories: Double?
    let protein_grams: Double
    let fat_grams: Double
    let carbs_grams: Double
}
