//
//  EditLogEntryView.swift
//  MacroTracker
//
//  Created by Gregory Paton on 1/30/26.
//
//  Modal form for editing an existing MealEntity.
//  Supports inline portion scaling: changing the portion amount
//  proportionally adjusts macros using per-unit "density" values
//  computed from the original meal data.
//

import SwiftUI

struct EditLogEntryView: View {
    @Environment(\.presentationMode) var presentationMode
    @Environment(\.managedObjectContext) var viewContext

    @ObservedObject var meal: MealEntity

    @StateObject private var aiViewModel = MacroViewModel(
        context: PersistenceController.shared.container.viewContext)

    // MARK: - Form State

    @State private var showDescribeSheet = false
    @State private var showSaveError = false
    @State private var showUpdateCachePrompt = false
    @State private var pendingCacheP: Double = 0
    @State private var pendingCacheF: Double = 0
    @State private var pendingCacheC: Double = 0
    @State private var pendingCachePortion: String = ""
    @State private var pendingCacheUnit: String = ""
    @State private var summary: String = ""
    @State private var timestamp: Date = Date()
    @State private var protein: String = ""
    @State private var carbs: String = ""
    @State private var fat: String = ""

    @State private var portion: String = ""
    @State private var portionUnit: String = "g"

    /// Macro amount per 1 unit of portion (e.g. grams of protein per slice).
    /// Used to proportionally scale macros when the portion amount changes.
    @State private var densityP: Double = 0
    @State private var densityC: Double = 0
    @State private var densityF: Double = 0

    enum Field: Hashable { case summary, portion, fat, carbs, protein }
    @FocusState private var focusedField: Field?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Button(action: { showDescribeSheet = true }) {
                        Label("Describe to AI", systemImage: "text.bubble")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section(header: Text("Meal Info")) {
                    TextField("Summary", text: $summary).focused($focusedField, equals: .summary)
                    DatePicker(
                        "Date", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
                }

                Section(header: Text("Portion (Scales Macros)")) {
                    HStack {
                        TextField("Amount", text: $portion)
                            .focused($focusedField, equals: .portion)
                            #if os(iOS)
                                .keyboardType(.decimalPad)
                            #endif
                            .onChange(of: portion) { _ in scaleMacros() }

                        Picker("Unit", selection: $portionUnit) {
                            ForEach(MealEntity.validUnits, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        // If unit changes (e.g. oz -> g), we might need to handle conversion
                        // But for simplicity, we assume user is just correcting the label here.
                    }
                }

                Section(header: Text("Total Macros")) {
                    HStack(spacing: 20) {
                        VStack(alignment: .center, spacing: 4) {
                            Text("Fat").font(.caption).foregroundColor(.secondary)
                            TextField("0", text: $fat)
                                .focused($focusedField, equals: .fat)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                        }
                        VStack(alignment: .center, spacing: 4) {
                            Text("Carbs").font(.caption).foregroundColor(.secondary)
                            TextField("0", text: $carbs)
                                .focused($focusedField, equals: .carbs)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                        }
                        VStack(alignment: .center, spacing: 4) {
                            Text("Protein").font(.caption).foregroundColor(.secondary)
                            TextField("0", text: $protein)
                                .focused($focusedField, equals: .protein)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section { Button("Save Changes") { saveChanges() } }
            }
            .navigationTitle("Edit Meal")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Save") { saveChanges() } }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Button(action: { moveFocus(-1) }) { Image(systemName: "chevron.up") }
                    Button(action: { moveFocus(1) }) { Image(systemName: "chevron.down") }
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .onChange(of: focusedField) { newValue in
                guard newValue != nil else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                }
            }
            .onAppear(perform: loadData)
            .alert("Save Failed", isPresented: $showSaveError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Could not save changes. Please try again.")
            }
            .sheet(isPresented: $showDescribeSheet) {
                DescribeMealView(
                    viewModel: aiViewModel,
                    contextID: meal.id?.uuidString ?? "edit_fallback",
                    onApply: { fat, carbs, protein, summary, portionSz, portionUt in
                        self.fat = String(format: "%.1f", fat)
                        self.carbs = String(format: "%.1f", carbs)
                        self.protein = String(format: "%.1f", protein)
                        if self.summary.isEmpty { self.summary = summary }
                        if let ps = portionSz, !ps.isEmpty { self.portion = ps }
                        if let pu = portionUt, MealEntity.validUnits.contains(pu) {
                            self.portionUnit = pu
                        }
                        // Rebase densities on the applied values so subsequent portion
                        // edits scale from the AI macros instead of the old meal's.
                        let portionValue = Double(self.portion) ?? 0
                        if portionValue > 0 {
                            densityF = fat / portionValue
                            densityC = carbs / portionValue
                            densityP = protein / portionValue
                        } else {
                            densityF = 0
                            densityC = 0
                            densityP = 0
                        }
                    }
                )
            }
            .alert(
                "Update saved meal with new values?",
                isPresented: $showUpdateCachePrompt
            ) {
                Button("Yes") {
                    MealCacheManager.shared.update(
                        named: summary,
                        p: pendingCacheP, f: pendingCacheF, c: pendingCacheC,
                        portion: pendingCachePortion, unit: pendingCacheUnit
                    )
                    presentationMode.wrappedValue.dismiss()
                }
                Button("No", role: .cancel) {
                    presentationMode.wrappedValue.dismiss()
                }
            } message: {
                Text("The saved meal template will be updated with the new macro values.")
            }
        }
    }

    // MARK: - Data Loading

    /// Populates form state from the MealEntity and computes per-unit densities.
    private func loadData() {
        summary = meal.summary ?? ""
        timestamp = meal.timestamp ?? Date()

        let p = meal.totalProtein
        let c = meal.totalCarbs
        let f = meal.totalFat

        protein = String(format: "%.1f", p)
        carbs = String(format: "%.1f", c)
        fat = String(format: "%.1f", f)

        // Load directly from MealEntity
        let storedPortion = meal.portion
        portion = String(format: "%.1f", storedPortion)
        portionUnit = meal.portionUnit ?? "g"

        // Calculate Density (Macro amount per 1 unit of portion)
        // e.g. if 2 slices = 20g protein, density = 10g/slice.
        if storedPortion > 0 {
            densityP = p / storedPortion
            densityC = c / storedPortion
            densityF = f / storedPortion
        }
    }

    // MARK: - Portion Scaling

    /// Recalculates macros from portion × density when the portion text changes.
    private func scaleMacros() {
        let newPortion = Double(portion) ?? 0
        guard newPortion > 0 else { return }
        // If the original portion was 0 or unset, densities were never computed —
        // skip scaling so existing macro values are preserved.
        guard densityP > 0 || densityC > 0 || densityF > 0 else { return }

        // Simple Scaling: NewAmount * Density
        // This works perfectly for "Slices", "Pieces", etc.
        // (Note: This assumes you aren't changing the Unit from "Slice" to "Grams" simultaneously)

        protein = String(format: "%.1f", newPortion * densityP)
        carbs = String(format: "%.1f", newPortion * densityC)
        fat = String(format: "%.1f", newPortion * densityF)
    }

    // MARK: - Save

    /// Writes form values back to the MealEntity and saves the context.
    /// If macros or portion changed and a saved meal template exists, prompts
    /// the user to update the template as well.
    private func saveChanges() {
        let newP = max(0, Double(protein) ?? 0)
        let newC = max(0, Double(carbs) ?? 0)
        let newF = max(0, Double(fat) ?? 0)
        let newPortion = max(0, Double(portion) ?? 0)

        // Detect if macros were changed MANUALLY (not just via scaling).
        // If the new macro value differs from (newPortion * density), the user tweaked the numbers.
        let densityChanged =
            abs(newP - (newPortion * densityP)) > 0.1 ||
            abs(newC - (newPortion * densityC)) > 0.1 ||
            abs(newF - (newPortion * densityF)) > 0.1

        // If the original meal had no portion (0), adding one is also considered a density change.
        let portionAddedFromZero = meal.portion == 0 && newPortion > 0

        meal.summary = summary
        meal.timestamp = timestamp
        meal.totalProtein = newP
        meal.totalCarbs = newC
        meal.totalFat = newF
        meal.portion = newPortion
        meal.portionUnit = portionUnit

        // Manually entering values resolves a failed/pending AI analysis.
        if meal.processingState != .completed {
            meal.processingState = .completed
            AppLog.shared.setMealError(nil, forMealID: meal.id)
        }

        do {
            try viewContext.save()
        } catch {
            viewContext.rollback()
            showSaveError = true
            return
        }

        // Offer to sync the saved meal template if density changed and one exists.
        // Pure scaling (changing portion without changing the macro-per-unit ratio)
        // should NOT trigger this prompt.
        if densityChanged || portionAddedFromZero,
            MealCacheManager.shared.find(named: summary) != nil {
            pendingCacheP = newP
            pendingCacheF = newF
            pendingCacheC = newC
            pendingCachePortion = String(format: "%.1f", newPortion)
            pendingCacheUnit = portionUnit
            showUpdateCachePrompt = true
        } else {
            presentationMode.wrappedValue.dismiss()
        }
    }

    /// Moves keyboard focus up (-1) or down (+1) through the field order.
    private func moveFocus(_ direction: Int) {
        let order: [Field] = [.summary, .portion, .fat, .carbs, .protein]
        guard let current = focusedField, let index = order.firstIndex(of: current) else { return }
        let next = index + direction
        if next >= 0 && next < order.count { focusedField = order[next] }
    }
}
