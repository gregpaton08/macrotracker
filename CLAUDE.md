# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

MacroTracker is a native iOS app (iOS 16.0+) for tracking daily macronutrient intake. It prioritizes simplicity and ease of use over high accuracy. Users log meals via natural language, and the app estimates macros using Google Gemini.

## Build & Run

This is a standard Xcode project with no external package dependencies (no SPM, CocoaPods, or Carthage).

```bash
# Build
xcodebuild build -project MacroTracker.xcodeproj -scheme MacroTracker -destination 'platform=iOS Simulator,name=iPhone 17'

# Run tests (test target exists but has no real tests yet)
xcodebuild test -project MacroTracker.xcodeproj -scheme MacroTracker -destination 'platform=iOS Simulator,name=iPhone 17'
```

No linter is configured.

## Architecture

**Pattern:** MVVM with a service layer.

**Data flow for meal logging:**
```
User text input → Gemini API (one-shot: description → structured JSON with macros)
                → save MealEntity to CoreData
```
If the user saves with blank macro fields, the meal is saved immediately as a
placeholder (`aiStatus = pending`) and macros are fetched in the background
(`MacroViewModel.saveAndAnalyzeInBackground`); failures set `aiStatus = failed`
with a tap-to-retry row and the reason recorded via `AppLog`.

- `MacroViewModel` is the central orchestrator — it coordinates API calls, macro calculation, and CoreData writes.
- Views observe `MacroViewModel` via `@ObservedObject`.

**Persistence:** CoreData with `NSPersistentCloudKitContainer` for automatic iCloud sync. Auto-migration is enabled. Merge policy is "property object trump" (local wins on conflict).

**Key services:**
- `GeminiClient` — sends meal descriptions / label photos / recipe photos to Gemini, receives structured JSON.
- `MealCacheManager` — CRUD for `CachedMealEntity`, which powers smart autocomplete and portion scaling.
- `HealthManager` — reads active energy, basal energy, and workouts from HealthKit (date-range queries).
- `HealthSyncService` — persists HealthKit data into `DailyEnergyEntity` / `WorkoutEntity`. Backfills 365 days once, refreshes the last 7 days on app open/foreground, and re-fetches a viewed day when stale. HealthKit overwrites a day only when it reports active energy > 0 (empty results may just mean no access). The UI reads the stored data, not HealthKit.
- `AppLog` — persistent diagnostic log (AI/network failures), viewable in Settings > Advanced > Error Log. Also tracks per-meal AI failure reasons.
- `OpenFoodFactsClient` — barcode → per-serving macros.
- `DataTransferManager` — JSON backup export/import (version 2 adds `dailyEnergy` and `workouts`).

**CoreData entities:**
- `MealEntity` — a logged meal with summary text and total macros. `totalCalories` is computed (P×4 + C×4 + F×9).
- `CachedMealEntity` — reusable meal templates for autocomplete; stores portion size/unit and macros, scales by ratio when portion differs.
- `DailyEnergyEntity` — one row per day: active and basal kcal plus `lastSynced`.
- `WorkoutEntity` — one row per HealthKit workout (UUID, raw `HKWorkoutActivityType`, start/end, duration, kcal).

**Burned calories:** `EnergySource` (`energy_source` in UserDefaults) is `active`, `total` (active + basal), or `workouts` (filtered by the Workout Types settings, which only apply in this mode). `EnergySource.burned(...)` is shared by DailyDashboard, TrendsView, and Settings.

**Date navigation:** `TrackerView` uses a `TabView` with a page range of 365 days back / 2 days forward from the initial date. Navigation (chevrons, calendar picker) is clamped to this range. `LazyView` defers page computation until visible.

## API Keys

Users configure an API key in-app via SettingsView, stored in UserDefaults:
- `"google_api_key"` — Google Gemini

## Entitlements

CloudKit and HealthKit are enabled. The app reads active energy, basal energy, and workout data from HealthKit.

## TODO directives

If you see a comment containing TODO be sure to keep it in the code. Do not remove it when rewriting code.
