import SkiCore
import SwiftUI

/// A trip still ahead, or going on now. The days skied while it lasts belong to it.
struct PlannedTrip: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Any moment on the first and last day, by this phone's clock.
    var start: Date
    var end: Date
    var resort: ResortPlace?
    /// Who's coming. Older trips don't have it.
    var people: [String]?

    static func starting(at resort: ResortPlace?) -> PlannedTrip {
        PlannedTrip(name: resort.map { "Trip to \($0.name)" } ?? "", start: .now, end: Calendar.current.date(byAdding: .day, value: 2, to: .now) ?? .now, resort: resort)
    }

    func holds(_ day: SkiDay) -> Bool {
        let c = Calendar.current, at = Date(timeIntervalSince1970: day.start)
        return at >= c.startOfDay(for: start) && at < (c.date(byAdding: .day, value: 1, to: c.startOfDay(for: end)) ?? end)
    }

    /// Whole days until it starts. Zero or less while it's on, nil once it's over.
    var wait: Int? {
        let c = Calendar.current, today = c.startOfDay(for: .now)
        guard c.startOfDay(for: end) >= today else { return nil }
        return c.dateComponents([.day], from: today, to: c.startOfDay(for: start)).day
    }

    var dates: String { (start..<max(end, start.addingTimeInterval(1))).formatted(Date.IntervalFormatStyle(date: .abbreviated)) }

    private static let place = URL.documentsDirectory.appending(path: "Trips.json")
    static func read() -> [PlannedTrip] { (try? JSONDecoder().decode([PlannedTrip].self, from: Data(contentsOf: place))) ?? [] }
    static func write(_ all: [PlannedTrip]) { try? JSONEncoder().encode(all).write(to: place, options: .atomic) }
}

/// A trip that's ahead or on now: who's coming, and what the snow is doing.
struct TripPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var editing = false
    @State private var inviting = false
    @State private var name = ""

    private var trip: PlannedTrip? { model.trips.first { $0.id == id } }

    var body: some View {
        Group {
            if let trip {
                VStack(spacing: 0) {
                    SheetHeader(title: trip.name, detail: trip.dates, close: { dismiss() }) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Add Someone", systemImage: "person.badge.plus") { inviting = true }
                            Button("Edit", systemImage: "pencil") { editing = true }
                            ShareLink("Send the Plan", item: plan(trip))
                        }
                        .buttonStyle(RoundStyle())
                    }
                    .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Riding With").font(.title3.weight(.heavy))
                                ScrollView(.horizontal) {
                                    HStack(alignment: .top, spacing: 18) {
                                        Button { inviting = true } label: {
                                            VStack(spacing: 6) { Image(systemName: "person.badge.plus").font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor).frame(width: 60, height: 60).background(Color.accentColor.opacity(0.13), in: .circle); Text("Add").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor) }
                                        }
                                        .buttonStyle(Press())
                                        ForEach(trip.people ?? [], id: \.self) { who in
                                            VStack(spacing: 6) { Avatar(name: who, side: 60); Text(who).font(.footnote.weight(.semibold)).lineLimit(1) }.frame(minWidth: 64)
                                                .contextMenu { Button("Remove \(who)", systemImage: "person.badge.minus", role: .destructive) { change { $0.people?.removeAll { $0 == who } } } }
                                        }
                                    }
                                }
                                .scrollIndicators(.hidden)
                                .cardBox(14)
                            }
                            if let resort = trip.resort {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Current Conditions").font(.title3.weight(.heavy))
                                    Button { dismiss(); Task { try? await Task.sleep(for: .milliseconds(450)); model.visit(resort) } } label: { ResortSnow(place: resort).cardBox(14) }.buttonStyle(CardButton())
                                }
                            }
                            let skied = model.days.filter(trip.holds)
                            if !skied.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("So Far").font(.title3.weight(.heavy))
                                    StatStrip(stats: SeasonSummary(skied).strip, counts: true)
                                }
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                }
            } else { Color.clear.onAppear { dismiss() } }
        }
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .sheet(isPresented: $editing) { if let trip { EditTrip(trip: trip, isNew: false) } }
        .alert("Who’s coming?", isPresented: $inviting) {
            TextField("Name", text: $name)
            Button("Add") { let who = name.trimmingCharacters(in: .whitespaces); if !who.isEmpty { change { if $0.people?.contains(who) != true { $0.people = ($0.people ?? []) + [who] } } }; name = "" }
            Button("Cancel", role: .cancel) { name = "" }
        }
    }

    private func change(_ how: (inout PlannedTrip) -> Void) { if let i = model.trips.firstIndex(where: { $0.id == id }) { how(&model.trips[i]) } }

    private func plan(_ t: PlannedTrip) -> String {
        [t.name, t.dates, t.resort?.name, t.people.flatMap { $0.isEmpty ? nil : "With \($0.formatted())" }].compactMap { $0 }.joined(separator: "\n")
    }
}

/// A resort's name over its week of snow.
struct ResortSnow: View {
    @Environment(AppModel.self) private var model
    let place: ResortPlace

    var body: some View {
        let c = model.conditions(place)
        VStack(spacing: 12) {
            HStack {
                Text(place.name).font(.headline.weight(.bold)).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            SnowWeek(conditions: c)
        }
        .contentShape(.rect)
        .task(id: place) { await c.load(place, library: model.library) }
    }
}

/// Makes a trip, or changes one.
struct EditTrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var trip: PlannedTrip
    let isNew: Bool
    @State private var known: [ResortPlace] = []
    @State private var deleting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: isNew ? "Add Trip" : "Edit Trip", detail: nil, close: { dismiss() }) {
                    Button("Save", systemImage: "checkmark") { save() }.buttonStyle(RoundStyle()).disabled(trip.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                VStack(spacing: 0) {
                    HStack { Text("Name"); TextField("Where to?", text: $trip.name).multilineTextAlignment(.trailing).submitLabel(.done) }.frame(minHeight: 52)
                    Divider()
                    DatePicker("First day", selection: $trip.start, displayedComponents: .date).frame(minHeight: 52)
                    Divider()
                    DatePicker("Last day", selection: $trip.end, in: trip.start..., displayedComponents: .date).frame(minHeight: 52)
                    Divider()
                    HStack {
                        Text("Resort")
                        Spacer()
                        Picker("Resort", selection: $trip.resort) {
                            Text("None").tag(ResortPlace?.none)
                            ForEach(known) { Text($0.name).tag(ResortPlace?.some($0)) }
                        }
                        .labelsHidden()
                    }
                    .frame(minHeight: 52)
                }
                .cardBox(14)
                if !isNew { Button("Delete Trip", systemImage: "trash") { deleting = true }.buttonStyle(WideStyle(tint: .riding)) }
            }
            .padding(16)
        }
        .background(Color.page).presentationDragIndicator(.visible).scrollDismissesKeyboard(.interactively)
        .onChange(of: trip.start) { if trip.end < trip.start { trip.end = trip.start } }
        .alert("Delete this trip?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { model.trips.removeAll { $0.id == trip.id }; dismiss() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The days you skied stay in your logbook.") }
        .task {
            var all = Recents.read()
            for place in [trip.resort, model.mountain.resort].compactMap({ $0 }) + (await model.library.known()) where !all.contains(where: { $0.name == place.name }) { all.append(place) }
            // The picker only shows a choice it can find in its list.
            if let mine = trip.resort, !all.contains(mine) { all.removeAll { $0.name == mine.name }; all.insert(mine, at: 0) }
            known = all
        }
    }

    private func save() {
        trip.name = trip.name.trimmingCharacters(in: .whitespaces)
        if let i = model.trips.firstIndex(where: { $0.id == trip.id }) { model.trips[i] = trip } else { model.trips.append(trip) }
        model.trips.sort { $0.start < $1.start }
        dismiss()
    }
}
