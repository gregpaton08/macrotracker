//
//  GeminiClient.swift
//  MacroTracker
//
//  Created by Gregory Paton on 2/5/26.
//
//  HTTP client for the Google Gemini API. Provides capabilities:
//    analyzeFood     — One-shot macro estimation (text → macros).
//    parseNutritionLabel — Multimodal vision (photo → label macros).
//

import Foundation
import OSLog
import UIKit

/// Generic proxy error body (used when decoding non-200 responses).
struct ApiResponse: Codable {
    let message: String
}

/// Native Gemini API error envelope: `{"error": {"code": 400, "message": "...", "status": "..."}}`.
struct GeminiErrorResponse: Codable {
    struct ErrorDetail: Codable {
        let code: Int?
        let message: String?
        let status: String?
    }
    let error: ErrorDetail
}

// MARK: - Gemini Client

class GeminiClient {
    private let session = URLSession.shared
    private let logger = Logger(subsystem: "com.macrotracker", category: "GeminiClient")
    private let apiKey: String
    private let model: String

    init(apiKey: String, model: String) {
        self.apiKey = apiKey
        self.model = model
    }

    // A hardcoded secret. It won't stop a dedicated hacker, but it stops casual internet bots from hitting your API.
    private let appSecret = "mt_ios_super_secret_v1"

    // MARK: - Anonymous Identity
    private var deviceId: String {
        let key = "anonymous_device_id"
        if let existingId = UserDefaults.standard.string(forKey: key) {
            return existingId
        } else {
            let newId = UUID().uuidString
            UserDefaults.standard.set(newId, forKey: key)
            return newId
        }
    }

    // MARK: - One-Shot Analysis

    /// Sends a food description directly to Gemini and receives complete macro
    /// estimates in a single round-trip.
    func analyzeFood(userText: String) async throws -> AIAnalysisResult {
        let urlString =
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        // validUnits
        // \\\"\(validUnits.joined(separator: "\\\", \\\""))\\\"
        let promptText = """
            You are a nutritionist. Analyze this food log: "\(userText)".

            1. Identify the food items and estimate portion sizes if not specified.
            2. Calculate the total macronutrients (Protein, Fat, Carbs) and Calories.
            3. If the input clearly states the total portion amount (e.g. "200g chicken", "1 cup oats"), \
            extract the numeric value and unit. Only populate portion fields when unambiguous — \
            if multiple foods are described or the amount is vague, leave them null.
            4. Do not include the portion size in the summary.
            5. Return ONLY valid JSON matching this schema:
            {
                "summary": "Short readable summary of food",
                "total_calories": number,
                "total_protein": number (grams),
                "total_carbs": number (grams),
                "total_fat": number (grams),
                "portion_size": "numeric string e.g. \\"200\\" or null if ambiguous",
                "portion_unit": "unit string e.g. \\"g\\", \\"oz\\", \\"ml\\", \\"serving\\" or null if ambiguous",
                "items": [
                    { "name": "Item Name", "estimated_calories": number }
                ]
            }
            """

        let requestBody = GeminiRequest(
            contents: [.init(parts: [.init(text: promptText)])],
            generationConfig: .init(response_mime_type: "application/json")
        )

        let data = try await performRequest(url: url, body: requestBody)
        let jsonText = try extractJSON(from: data)
        guard let cleanData = jsonText.data(using: .utf8) else {
            throw URLError(.cannotParseResponse)
        }

        do {
            return try JSONDecoder().decode(AIAnalysisResult.self, from: cleanData)
        } catch {
            AppLog.shared.error(
                "Gemini",
                "Could not decode analysis for \"\(userText.prefix(80))\": \(error.localizedDescription). Response: \(jsonText.prefix(300))"
            )
            throw URLError(
                .cannotParseResponse,
                userInfo: [
                    NSLocalizedDescriptionKey: "The AI returned an unexpected response format."
                ])
        }
    }

    // MARK: - Nutrition Label Scanning

    /// Sends a photo of a nutrition facts label to Gemini Vision and extracts
    /// macro values directly from the label.
    func parseNutritionLabel(image: UIImage) async throws -> ParsedNutritionLabel {
        guard let jpegData = image.jpegData(compressionQuality: 0.8) else {
            throw URLError(
                .cannotParseResponse,
                userInfo: [NSLocalizedDescriptionKey: "Failed to convert image to JPEG."])
        }
        let base64String = jpegData.base64EncodedString()

        let urlString =
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        let prompt = """
            Analyze this nutrition facts label photo and extract the macronutrient information.
            Return ONLY valid JSON with this schema:
            {
              "description": "food name from the label if visible, otherwise null",
              "serving_size": "numeric serving size value as a string (e.g. \"28\"), or null if not visible",
              "serving_unit": "serving unit (e.g. \"g\", \"ml\", \"oz\"), or null if not visible",
              "calories": number or null,
              "protein_grams": number,
              "fat_grams": number,
              "carbs_grams": number
            }
            Extract the values exactly as printed on the label. If a macro value is not visible, use 0.
            """

        let requestBody = GeminiRequest(
            contents: [
                .init(parts: [
                    .init(text: prompt, inlineData: nil),
                    .init(text: nil, inlineData: .init(mimeType: "image/jpeg", data: base64String))
                ])
            ],
            generationConfig: .init(response_mime_type: "application/json")
        )

        let data = try await performRequest(url: url, body: requestBody)
        let jsonText = try extractJSON(from: data)
        logger.debug("Nutrition label JSON: \(jsonText)")

        guard let cleanData = jsonText.data(using: .utf8) else {
            throw URLError(
                .cannotParseResponse,
                userInfo: [
                    NSLocalizedDescriptionKey: "Could not parse the nutrition label response."
                ])
        }

        return try JSONDecoder().decode(ParsedNutritionLabel.self, from: cleanData)
    }

    // MARK: - Recipe Scanning

    /// Sends a photo of a cookbook recipe to Gemini Vision and estimates
    /// per-serving macros by identifying ingredients and portion count.
    func parseRecipe(image: UIImage) async throws -> ParsedNutritionLabel {
        guard let jpegData = image.jpegData(compressionQuality: 0.8) else {
            throw URLError(
                .cannotParseResponse,
                userInfo: [NSLocalizedDescriptionKey: "Failed to convert image to JPEG."])
        }
        let base64String = jpegData.base64EncodedString()

        let urlString =
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        // TODO: have this return the macros for the entire recipe, as well as the recipe weight in grams.
        let prompt = """
            Analyze this recipe photo from a cookbook. Identify the recipe name, all ingredients \
            with their quantities, and the number of servings.
            Estimate the total macronutrients for the entire recipe, then calculate per-serving values.
            Return ONLY valid JSON with this schema:
            {
              "description": "recipe name",
              "serving_size": "1",
              "serving_unit": "serving",
              "calories": number per serving or null,
              "protein_grams": number per serving,
              "fat_grams": number per serving,
              "carbs_grams": number per serving
            }
            If the number of servings is not stated, estimate based on context or assume 4.
            If a macro value cannot be determined, use 0.
            """

        let requestBody = GeminiRequest(
            contents: [
                .init(parts: [
                    .init(text: prompt, inlineData: nil),
                    .init(text: nil, inlineData: .init(mimeType: "image/jpeg", data: base64String))
                ])
            ],
            generationConfig: .init(response_mime_type: "application/json")
        )

        let data = try await performRequest(url: url, body: requestBody)
        let jsonText = try extractJSON(from: data)
        logger.debug("Recipe scan JSON: \(jsonText)")

        guard let cleanData = jsonText.data(using: .utf8) else {
            throw URLError(
                .cannotParseResponse,
                userInfo: [NSLocalizedDescriptionKey: "Could not parse the recipe response."])
        }

        return try JSONDecoder().decode(ParsedNutritionLabel.self, from: cleanData)
    }

    // MARK: - Shared Helpers

    /// Sends an encoded request body to the Gemini API (or proxy) and returns the raw response data.
    /// Handles 429 rate-limiting and other HTTP errors with descriptive messages.
    private func performRequest(url: URL, body: GeminiRequest) async throws -> Data {
        let useProxy = UserDefaults.standard.bool(forKey: "use_aws_proxy")
        let proxyURLString = UserDefaults.standard.string(forKey: "aws_proxy_url") ?? ""

        var targetURL = url
        var request: URLRequest

        if useProxy, !proxyURLString.isEmpty, var components = URLComponents(string: proxyURLString) {
            // Append the model as a query param so the proxy can forward to the right endpoint.
            var queryItems = components.queryItems ?? []
            queryItems.append(URLQueryItem(name: "model", value: model))
            components.queryItems = queryItems
            targetURL = components.url ?? url
            request = URLRequest(url: targetURL)
            request.httpMethod = "POST"
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            request.addValue(appSecret, forHTTPHeaderField: "X-App-Secret")
            request.addValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        } else {
            request = URLRequest(url: targetURL)
            request.httpMethod = "POST"
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            request.addValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        }

        logger.debug("performRequest → \(targetURL.absoluteString)")
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            AppLog.shared.error("Network", "Request to \(targetURL.host ?? "server") failed: \(error.localizedDescription)")
            throw error
        }

        if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.statusCode == 429 {
                let body = String(data: data, encoding: .utf8) ?? "<unreadable>"
                AppLog.shared.warning("Gemini", "Rate limited (HTTP 429). Response: \(body.prefix(300))")
                throw URLError(
                    .badServerResponse,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Rate limited by Gemini API. Please try again shortly."
                    ])
            }
            if httpResponse.statusCode != 200 {
                let responseBody = String(data: data, encoding: .utf8) ?? "Empty/Non-UTF8 Body"

                AppLog.shared.error("Gemini", """
                    HTTP \(httpResponse.statusCode) from \(httpResponse.url?.host ?? "server"): \(responseBody.prefix(300))
                    """)

                // Native Gemini errors nest the message: {"error": {"message": ...}}
                if let decoded = try? JSONDecoder().decode(GeminiErrorResponse.self, from: data),
                   let message = decoded.error.message {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: message])
                }
                // Proxy errors use a flat {"message": ...}
                if let decoded = try? JSONDecoder().decode(ApiResponse.self, from: data) {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: decoded.message])
                }

                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Server returned \(httpResponse.statusCode)"])
            }
        }

        return data
    }

    /// Decodes a `GeminiResponse`, pulls the first candidate's text, and strips
    /// any Markdown code-fence wrappers that Gemini sometimes adds.
    private func extractJSON(from data: Data) throws -> String {
        let geminiResponse = try JSONDecoder().decode(GeminiResponse.self, from: data)
        guard var jsonText = geminiResponse.firstText else {
            // Build a specific reason so failures are diagnosable instead of generic.
            var reason = "The AI returned an empty response."
            if let blockReason = geminiResponse.promptFeedback?.blockReason {
                reason = "The request was blocked by Gemini (\(blockReason))."
            } else if let finishReason = geminiResponse.candidates?.first?.finishReason,
                      finishReason != "STOP" {
                reason = "The AI response was cut short (\(finishReason))."
            }
            let raw = String(data: data, encoding: .utf8) ?? "<non-UTF8>"
            AppLog.shared.error("Gemini", "\(reason) Raw response: \(raw.prefix(300))")
            throw URLError(
                .cannotParseResponse,
                userInfo: [NSLocalizedDescriptionKey: reason])
        }
        // Strip Markdown code fences
        jsonText =
            jsonText
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Fallback: if the model added prose around the JSON, extract the outermost object.
        if !jsonText.hasPrefix("{"),
           let start = jsonText.firstIndex(of: "{"),
           let end = jsonText.lastIndex(of: "}") {
            jsonText = String(jsonText[start...end])
        }
        return jsonText
    }
}
