//
//  HealthManager.swift
//  MacroTracker
//
//  Created by Gregory Paton on 2/2/26.
//
//  Singleton that reads active energy, basal (resting) energy, and workouts
//  from HealthKit. Queries cover date ranges with per-day buckets so
//  HealthSyncService can backfill and refresh many days at once.
//

import Foundation
import OSLog

#if os(iOS)
    import HealthKit
#endif

class HealthManager: ObservableObject {
    static let shared = HealthManager()
    private let logger = Logger(subsystem: "com.macrotracker", category: "HealthManager")

    /// `true` when the user has denied HealthKit access; drives a UI banner.
    @Published var authorizationDenied = false

    #if os(iOS)
        let healthStore = HKHealthStore()
    #endif

    // MARK: - Authorization

    /// Requests read-only access to active energy, basal energy, and workouts.
    /// Returns once the user has answered the prompt (immediately if they already have).
    func requestAuthorization() async {
        #if os(iOS)
            guard HKHealthStore.isHealthDataAvailable() else {
                logger.warning("HealthKit not available on this device.")
                return
            }

            let readTypes: Set<HKObjectType> = [
                HKQuantityType(.activeEnergyBurned),
                HKQuantityType(.basalEnergyBurned),
                HKObjectType.workoutType()
            ]

            do {
                try await healthStore.requestAuthorization(toShare: [], read: readTypes)
            } catch {
                logger.error("HealthKit auth error: \(error.localizedDescription)")
                await MainActor.run { self.authorizationDenied = true }
            }
        #endif
    }

    // MARK: - Energy

    /// Returns kcal per calendar day (keyed by start of day) for `[start, end)`.
    /// Days with no samples are omitted.
    #if os(iOS)
        func fetchDailyEnergy(
            _ identifier: HKQuantityTypeIdentifier, from start: Date, to end: Date
        ) async -> [Date: Double] {
            guard HKHealthStore.isHealthDataAvailable() else { return [:] }
            let calendar = Calendar.current
            let rangeStart = calendar.startOfDay(for: start)
            let predicate = HKQuery.predicateForSamples(
                withStart: rangeStart, end: end, options: .strictStartDate)

            return await withCheckedContinuation { continuation in
                let query = HKStatisticsCollectionQuery(
                    quantityType: HKQuantityType(identifier),
                    quantitySamplePredicate: predicate,
                    options: .cumulativeSum,
                    anchorDate: rangeStart,
                    intervalComponents: DateComponents(day: 1)
                )
                query.initialResultsHandler = { _, collection, error in
                    if let error = error {
                        self.logger.error("Energy query failed: \(error.localizedDescription)")
                    }
                    var totals: [Date: Double] = [:]
                    collection?.enumerateStatistics(from: rangeStart, to: end) { stats, _ in
                        if let sum = stats.sumQuantity() {
                            totals[calendar.startOfDay(for: stats.startDate)] =
                                sum.doubleValue(for: .kilocalorie())
                        }
                    }
                    continuation.resume(returning: totals)
                }
                healthStore.execute(query)
            }
        }
    #endif

    // MARK: - Workouts

    /// Returns all `HKWorkout` samples that started in `[start, end)`.
    #if os(iOS)
        func fetchWorkouts(from start: Date, to end: Date) async -> [HKWorkout] {
            guard HKHealthStore.isHealthDataAvailable() else { return [] }
            let predicate = HKQuery.predicateForSamples(
                withStart: start, end: end, options: .strictStartDate)

            return await withCheckedContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: .workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit,
                    sortDescriptors: nil
                ) { _, samples, error in
                    if let error = error {
                        self.logger.error("Workout query failed: \(error.localizedDescription)")
                    }
                    continuation.resume(returning: samples as? [HKWorkout] ?? [])
                }
                healthStore.execute(query)
            }
        }
    #endif
}
