import Charts
import MapKit
import SwiftUI

@available(iOS 26.0, *)
struct GagarkaLeoJournalStatsView: View {
    @ObservedObject var journal: GagarkaLeoJournal
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var steps: [GagarkaLeoJournal.DailySteps] = []
    @State private var points: [GagarkaLeoRoutePoint] = []
    @State private var counts: GagarkaLeoNotesDelivery.DayCounts?
    @State private var routeError = false
    @State private var countsError = false

    private let delivery = GagarkaLeoNotesDelivery.shared

    private var week: [GagarkaLeoJournal.DailySteps] {
        steps.map { item in
            guard Calendar.current.isDateInToday(item.day), let today = journal.stepsToday else { return item }
            return GagarkaLeoJournal.DailySteps(day: item.day, count: today)
        }
    }

    var body: some View {
        List {
            Section {
                DatePicker("День", selection: $day, in: ...Date.now, displayedComponents: .date)
                LabeledContent("Диалоги", value: counts.map { String($0.conversations) } ?? "—")
                LabeledContent("Фрагменты", value: counts.map { String($0.records) } ?? "—")
                if countsError { Text("Не удалось прочитать сохранённые записи.").foregroundStyle(.secondary) }
                Button("Выгрузить сейчас", systemImage: "arrow.up.circle") {
                    Task { await journal.sendPending() }
                }
                .disabled(!journal.paired || !journal.hasPendingUpload || journal.uploading || journal.pairingInProgress)
                if let status = journal.deliveryStatus { Text(status).foregroundStyle(.secondary) }
            }
            Section("Шаги за 7 дней") {
                stepSummary
            }
            Section("Маршрут") {
                Toggle("Записывать маршрут", isOn: Binding(get: { journal.routeTracking }, set: journal.setRouteTracking))
                if let status = journal.routeStatus { Text(status).foregroundStyle(.secondary) }
                if routeError {
                    Text("Не удалось открыть маршрут.").foregroundStyle(.secondary)
                } else if points.isEmpty {
                    Text("За этот день точек маршрута нет.").foregroundStyle(.secondary)
                } else {
                    routeMap
                }
            }
        }
        .navigationTitle("Статистика и маршрут")
        .onAppear { journal.setStepsViewVisible(true) }
        .onDisappear { journal.setStepsViewVisible(false) }
        .task(id: "\(day.timeIntervalSinceReferenceDate):\(journal.stepsEnabled):\(journal.stepsToday != nil)") {
            await loadSteps()
        }
        .task(id: "\(day.timeIntervalSinceReferenceDate):\(journal.routeRevision)") { await loadRoute() }
        .task(id: "\(day.timeIntervalSinceReferenceDate):\(journal.transcriptRevision)") { await loadCounts() }
        .refreshable {
            await loadSteps()
            await loadRoute()
            await loadCounts()
        }
    }

    @ViewBuilder
    private var stepSummary: some View {
        if !journal.stepsEnabled {
            Button("Включить шагомер") { journal.setStepsEnabled(true) }
        } else if let start = week.first?.day, let last = week.last?.day,
                  let end = Calendar.current.date(byAdding: .day, value: 1, to: last),
                  week.contains(where: { $0.count != nil }) {
            LabeledContent("Всего", value: week.compactMap(\.count).reduce(0, +).formatted())
            LabeledContent("Дней с данными", value: "\(week.compactMap(\.count).count) из \(week.count)")
            Chart(week) { item in
                if let count = item.count {
                    BarMark(x: .value("День", item.day, unit: .day), y: .value("Шаги", count))
                }
            }
            .chartXScale(domain: start...end)
            .chartXAxis {
                AxisMarks(values: week.map(\.day)) {
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                }
            }
            .frame(height: 145)
        } else {
            Text(journal.stepStatus ?? "Данные шагомера за выбранную неделю недоступны.")
                .foregroundStyle(.secondary)
        }
    }

    private var routeMap: some View {
        let paths = Dictionary(grouping: points, by: \.segment)
        return Map {
            ForEach(paths.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                let coordinates = (paths[id] ?? []).map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                if coordinates.count >= 2 {
                    MapPolyline(coordinates: coordinates).stroke(.blue, lineWidth: 4)
                } else if let coordinate = coordinates.first {
                    Marker("Точка маршрута", coordinate: coordinate)
                }
            }
        }
        .id(day)
        .frame(height: 280)
    }

    private func loadSteps() async {
        let selected = day
        let data = await journal.weeklySteps(endingOn: selected)
        if !Task.isCancelled, day == selected { steps = data }
    }

    private func loadRoute() async {
        let selected = day
        do {
            let saved = try await delivery.route(on: selected)
            if !Task.isCancelled, day == selected {
                points = saved
                routeError = false
            }
        } catch {
            if !Task.isCancelled, day == selected {
                points = []
                routeError = true
            }
        }
    }

    private func loadCounts() async {
        let selected = day
        do {
            let saved = try await delivery.dayCounts(on: selected)
            if !Task.isCancelled, day == selected {
                counts = saved
                countsError = false
            }
        } catch {
            if !Task.isCancelled, day == selected {
                counts = nil
                countsError = true
            }
        }
    }
}
