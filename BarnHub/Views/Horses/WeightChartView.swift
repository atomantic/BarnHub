import Charts
import SwiftUI
import SwiftData

struct WeightChartView: View {
    let horseID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext
    @State private var toast = ToastState()
    @State private var showDeleteConfirmation = false
    @State private var entryToDelete: PendingDeletion?

    private var horse: Horse? {
        modelContext.existingModel(for: horseID)
    }

    private var entries: [WeightEntry] {
        (horse?.weightEntries ?? []).sorted { $0.date < $1.date }
    }

    var body: some View {
        let sortedEntries = entries
        let minWeight = sortedEntries.map(\.weight).min() ?? 0
        let maxWeight = sortedEntries.map(\.weight).max() ?? 0
        return Group {
            if sortedEntries.isEmpty {
                EmptyStateView(
                    icon: "scalemass",
                    title: "No Weight Records",
                    subtitle: "Log weights from the Health Timeline to see trends."
                )
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        summaryCards(sortedEntries: sortedEntries, minWeight: minWeight, maxWeight: maxWeight)
                        chartSection(sortedEntries: sortedEntries, minWeight: minWeight, maxWeight: maxWeight)
                        historySection(sortedEntries: sortedEntries)
                    }
                    .padding()
                }
                .background(Color.barnOffWhite)
            }
        }
        .navigationTitle("Weight Trend")
        .inlineNavTitle()
        .overlay {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Weight Entry",
                message: "Delete the weight entry from \(entryToDelete?.name ?? "")?",
                confirmTitle: "Delete",
                confirmRole: .destructive
            ) {
                if let pending = entryToDelete {
                    deleteEntry(id: pending.id)
                }
            }
        }
        .onChange(of: showDeleteConfirmation) { _, isPresented in
            if !isPresented { entryToDelete = nil }
        }
        .toast(toast)
    }

    // MARK: - Summary Cards

    private func summaryCards(sortedEntries: [WeightEntry], minWeight: Double, maxWeight: Double) -> some View {
        let weightChange: Double? = {
            guard sortedEntries.count >= 2,
                  let first = sortedEntries.first,
                  let last = sortedEntries.last else { return nil }
            return last.weight - first.weight
        }()
        return HStack(spacing: 12) {
            weightCard(
                title: "Current",
                value: "\(Int(sortedEntries.last?.weight ?? 0))",
                unit: "lbs",
                color: .barnGreen
            )
            weightCard(
                title: "Range",
                value: "\(Int(minWeight))–\(Int(maxWeight))",
                unit: "lbs",
                color: .barnBrown
            )
            if let change = weightChange {
                weightCard(
                    title: "Change",
                    value: "\(change >= 0 ? "+" : "")\(Int(change))",
                    unit: "lbs",
                    color: change >= 0 ? .barnGreen : .red
                )
            }
        }
    }

    private func weightCard(title: String, value: String, unit: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .fontDesign(.rounded)
                .foregroundStyle(color)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
            Text(unit)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.barnCardBackground)
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
        )
    }

    // MARK: - Chart

    private func chartSection(sortedEntries: [WeightEntry], minWeight: Double, maxWeight: Double) -> some View {
        WeightTrendChart(sortedEntries: sortedEntries, minWeight: minWeight, maxWeight: maxWeight)
    }

    // MARK: - History

    private func historySection(sortedEntries: [WeightEntry]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History")
                .font(.headline)

            // Each entry's change from the one before, in one pass.
            let rows = sortedEntries.indices.reversed().map { index in
                HistoryRow(entry: sortedEntries[index], previous: index > 0 ? sortedEntries[index - 1] : nil)
            }
            ForEach(rows) { row in
                let entry = row.entry
                HStack {
                    Image(systemName: "scalemass.fill")
                        .font(.caption)
                        .foregroundStyle(.barnGreen)
                        .frame(width: 24)
                    Text("\(Int(entry.weight)) lbs")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(entry.date.shortFormatted)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let change = row.change {
                        Text("\(change >= 0 ? "+" : "")\(Int(change))")
                            .font(.caption)
                            .foregroundStyle(change >= 0 ? .barnGreen : .red)
                            .frame(width: 50, alignment: .trailing)
                    }
                    Button {
                        confirmDeletion(of: entry)
                    } label: {
                        Label("Delete Weight Entry", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Delete", role: .destructive) {
                        confirmDeletion(of: entry)
                    }
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.barnCardBackground)
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
        )
    }

    private func confirmDeletion(of entry: WeightEntry) {
        entryToDelete = PendingDeletion(id: entry.persistentModelID, name: entry.date.shortFormatted)
        showDeleteConfirmation = true
    }

    private func deleteEntry(id: PersistentIdentifier) {
        guard let horse,
              let entry: WeightEntry = modelContext.existingModel(for: id),
              entry.horse?.persistentModelID == horseID,
              modelContext.prepareForEdit(reportingTo: toast) else { return }
        RecordRemoval.stageDeletion(of: entry, from: horse, in: modelContext)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.show(appLocalized("Weight entry deleted", comment: "Confirmation after deleting a weight entry"))
    }
}

private struct HistoryRow: Identifiable {
    let entry: WeightEntry
    let change: Double?

    init(entry: WeightEntry, previous: WeightEntry?) {
        self.entry = entry
        self.change = previous.map { entry.weight - $0.weight }
    }

    var id: PersistentIdentifier { entry.persistentModelID }
}

/// The weight chart. Holds the drag selection itself, so scrubbing redraws only
/// the chart, not the summary and history (#32).
private struct WeightTrendChart: View {
    let sortedEntries: [WeightEntry]
    let minWeight: Double
    let maxWeight: Double

    @State private var selectedEntryID: PersistentIdentifier?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Weight Over Time")
                .font(.headline)

            let yMin = max(0, minWeight - 50)
            let yMax = maxWeight + 50

            Chart(sortedEntries, id: \.persistentModelID) { entry in
                LineMark(
                    x: .value("Date", entry.date, unit: .day),
                    y: .value("Weight", entry.weight)
                )
                .foregroundStyle(Color.barnGreen)
                .symbol(Circle())
                .interpolationMethod(.catmullRom)

                AreaMark(
                    x: .value("Date", entry.date, unit: .day),
                    y: .value("Weight", entry.weight)
                )
                .foregroundStyle(Color.barnGreen.opacity(0.1))
                .interpolationMethod(.catmullRom)

                if selectedEntryID == entry.persistentModelID {
                    PointMark(
                        x: .value("Date", entry.date, unit: .day),
                        y: .value("Weight", entry.weight)
                    )
                    .foregroundStyle(Color.barnGreen)
                    .symbolSize(100)
                    .annotation(position: .top, spacing: 8) {
                        VStack(spacing: 2) {
                            Text("\(Int(entry.weight)) lbs")
                                .font(.caption.weight(.bold))
                            Text(entry.date.shortFormatted)
                                .font(.caption2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.barnCardBackground)
                                .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                        )
                    }
                }
            }
            .chartYScale(domain: yMin...yMax)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisValueLabel {
                        if let weight = value.as(Double.self) {
                            Text("\(Int(weight))")
                        }
                    }
                    AxisGridLine()
                }
            }
            .chartXAxis {
                AxisMarks { value in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    AxisGridLine()
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    selectEntry(at: value.location, proxy: proxy, geometry: geometry, entries: sortedEntries)
                                }
                                .onEnded { _ in
                                    selectedEntryID = nil
                                }
                        )
                }
            }
            .frame(height: 240)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.barnCardBackground)
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
        )
    }

    private func selectEntry(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy, entries: [WeightEntry]) {
        guard let frame = proxy.plotFrame else { return }
        let plotFrame = geometry[frame]
        let xPosition = location.x - plotFrame.origin.x
        guard let date: Date = proxy.value(atX: xPosition),
              let nearest = Self.nearestIndex(to: date, in: entries) else { return }
        let id = entries[nearest].persistentModelID
        // Only a change of entry invalidates the view, not every drag event.
        if id != selectedEntryID { selectedEntryID = id }
    }

    /// The index of the entry closest to `date` in date-sorted `entries`, by
    /// binary search.
    static func nearestIndex(to date: Date, in entries: [WeightEntry]) -> Int? {
        guard !entries.isEmpty else { return nil }
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].date < date { low = mid + 1 } else { high = mid }
        }
        if low == 0 { return 0 }
        if low == entries.count { return entries.count - 1 }
        let before = date.timeIntervalSince(entries[low - 1].date)
        let after = entries[low].date.timeIntervalSince(date)
        return before <= after ? low - 1 : low
    }
}
