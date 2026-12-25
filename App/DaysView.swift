import SkiCore
import SwiftUI
import UniformTypeIdentifiers

/// Every day out, newest first, gathered into trips and seasons.
struct DaysView: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var searching = false
    @State private var search = ""
    @State private var resort: String?
    @State private var year: Int?
    @State private var trips: [Trip] = []
    @State private var deleting: SkiDay?
    @FocusState private var typing: Bool

    private var looking: Bool { resort != nil || year != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty }
    private var shown: [SkiDay] {
        model.days.filter { (resort == nil || $0.resort == resort) && (year == nil || SeasonSummary.season(of: $0) == year) && $0.matches(search) }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            VStack(spacing: 0) {
                header.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 10)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if model.days.isEmpty { welcome } else { log }
                    }
                    .frame(maxWidth: 760).frame(maxWidth: .infinity)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 20)
                }
                .scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
            .background(Color.page)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppModel.Page.self) { page in
                switch page {
                case .trip(let id): if let trip = groups.first(where: { $0.trip.id == id })?.trip { TripView(trip: trip, planned: planned(trip)) }
                    // Its days were deleted, or no longer belong together.
                    else { Color.page.onAppear { model.path.removeAll() } }
                case .season: SeasonView(all: true)
                case .year(let year): SeasonView(start: year)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.slopesDay, .skiDay] + UTType.maps, allowsMultipleSelection: true) { result in
            guard case .success(let files) = result else { return }
            Task { for file in files { await model.importDay(file) } }
        }
        .alert("Delete this day?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { day in
            Button("Delete", role: .destructive) { model.delete(day) }
            Button("Cancel", role: .cancel) {}
        } message: { day in Text("\(day.resort), \(Show.date(day)). Its track and notes will be gone for good.") }
        // A filter for something that's no longer in the logbook would leave it looking empty.
        .onChange(of: model.days) {
            if let resort, !resorts.contains(resort) { self.resort = nil }
            if let year, !years.contains(year) { self.year = nil }
        }
        .task(id: model.days.map(\.id)) {
            let days = model.days, store = model.store
            trips = await Task.detached { Trip.among(days, place: store.place) }.value
        }
    }

    // MARK: Top

    private var header: some View {
        VStack(spacing: 12) {
            HStack {
                Menu {
                    Button("Import a Day", systemImage: "square.and.arrow.down") { importing = true }
                    Button("Add a Trip", systemImage: "suitcase") { model.modal = .add }
                    if !model.days.isEmpty {
                        Divider()
                        Button("Search", systemImage: "magnifyingglass") { withAnimation(.snappy) { searching = true }; typing = true }
                    }
                } label: { Label("Add", systemImage: "plus") }.buttonStyle(RoundStyle())
                Text("Logbook").font(.title.weight(.heavy)).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                Button { model.modal = .settings } label: { Avatar(name: AppModel.myName) }.buttonStyle(Press()).accessibilityLabel("Settings")
            }
            if searching || model.days.count > 6 {
                HStack(spacing: 8) {
                    SearchField(prompt: "Resort, trail, notes or date", text: $search).focused($typing)
                    if resorts.count > 1 || years.count > 1 { filter }
                    if searching { Button("Done") { withAnimation(.snappy) { (searching, search, resort, year) = (false, "", nil, nil) }; typing = false }.font(.headline) }
                }
            }
        }
    }

    private var resorts: [String] { Set(model.days.map(\.resort)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var years: [Int] { Set(model.days.map(SeasonSummary.season)).sorted(by: >) }

    private var filter: some View {
        Menu("Filter", systemImage: resort != nil || year != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
            if resorts.count > 1 {
                Picker("Resort", selection: $resort) {
                    Text("Every Resort").tag(String?.none)
                    ForEach(resorts, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            if years.count > 1 {
                Picker("Season", selection: $year) {
                    Text("Every Season").tag(Int?.none)
                    ForEach(years, id: \.self) { Text(SeasonSummary.label($0)).tag(Int?.some($0)) }
                }
            }
        }
        .buttonStyle(RoundStyle())
        .accessibilityValue([resort, year.map(SeasonSummary.label)].compactMap { $0 }.joined(separator: ", "))
    }

    // MARK: The log

    @ViewBuilder private var log: some View {
        let shown = shown
        if looking {
            ForEach(shown) { day in card { row(day, found: search.count > 1 ? day.named(search) : []) } }
            if shown.isEmpty { ContentUnavailableView.search(text: search).padding(.top, 40) }
        } else {
            let all = SeasonSummary(model.days)
            if let year = story { YearBanner(season: year) { model.year = year } }
            Button { model.path.append(.season) } label: {
                HStack {
                    StatStrip(stats: [Stat(value: "\(all.days) \(all.days == 1 ? "day" : "days")", name: "recorded", symbol: "calendar"),
                                      Stat(value: Show.height(all.vertical), name: "vertical", symbol: "arrow.down"),
                                      Stat(value: "\(all.runs) \(all.runs == 1 ? "run" : "runs")", name: "down", symbol: "arrow.triangle.2.circlepath")], counts: true).clipped()
                    Image(systemName: "chart.bar.xaxis").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(CardButton()).padding(.horizontal, 2)
            .accessibilityLabel("All seasons, \(all.days) \(all.days == 1 ? "day" : "days"), \(Show.height(all.vertical)), \(all.runs) \(all.runs == 1 ? "run" : "runs")")
            upcoming
            ForEach(seasons(shown), id: \.name) { season in
                let s = SeasonSummary(season.days)
                Button { model.path.append(.year(season.year)) } label: { HStack { VStack(alignment: .leading, spacing: 2) {
                    Text("\(season.name) Season").font(.title2.weight(.heavy)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Label("\(s.days) \(s.days == 1 ? "day" : "days")", systemImage: "calendar")
                        Text("|").foregroundStyle(.quaternary).accessibilityHidden(true)
                        Label(Show.height(s.vertical), systemImage: "arrow.down")
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).labelStyle(Close())
                }
                    Spacer()
                    Image(systemName: "chart.bar.xaxis").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }.contentShape(.rect) }
                .buttonStyle(CardButton()).padding(.top, 10).padding(.horizontal, 2)
                ForEach(groups.filter { g in season.days.contains { $0.id == g.trip.days.last?.id } }, id: \.trip.id) { group in
                    if group.named {
                        card {
                            Button { model.path.append(.trip(group.trip.id)) } label: { tripHead(group.trip) }.buttonStyle(CardButton())
                            ForEach(group.trip.days.reversed()) { day in Divider(); row(day) }
                        }
                    } else { card { row(group.trip.days[0]) } }
                }
            }
        }
    }

    private struct Close: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title } }
    }

    @ViewBuilder private var upcoming: some View {
        let ahead = model.trips.filter { $0.wait != nil }
        HStack {
            Text("Upcoming").font(.title2.weight(.heavy)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Add Trip") { model.modal = .add }.font(.headline).frame(minHeight: 44)
        }
        .padding(.top, 4)
        if !ahead.isEmpty {
            card {
                ForEach(ahead) { t in
                    Button { model.modal = .trip(t) } label: {
                        HStack(spacing: 14) {
                            let wait = t.wait ?? 0
                            VStack(spacing: 0) {
                                Text(wait <= 0 ? "Now" : "\(wait)").font(wait <= 0 ? .headline : .title3.weight(.heavy)).foregroundStyle(wait <= 0 ? Color.riding : .primary)
                                if wait > 0 { Text(wait == 1 ? "day" : "days").font(.caption).foregroundStyle(.secondary) }
                            }
                            .frame(width: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.headline.weight(.bold)).lineLimit(1)
                                Text(t.dates).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 62).contentShape(.rect)
                    }
                    .buttonStyle(CardButton())
                    if t.id != ahead.last?.id { Divider() }
                }
            }
        }
    }

    private func card(@ViewBuilder _ inside: () -> some View) -> some View {
        VStack(spacing: 0, content: inside).padding(.horizontal, 14).padding(.vertical, 2).background(Color.card, in: .rect(cornerRadius: 22))
    }

    private func tripHead(_ t: Trip) -> some View {
        let s = SeasonSummary(t.days)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(planned(t)?.name ?? "\(s.days)-Day Trip to \(t.resorts.first ?? "")").font(.headline.weight(.heavy)).lineLimit(1)
                Text("\(s.days) \(s.days == 1 ? "day" : "days") | \(Show.runs(s.runs)) | \(Show.height(s.vertical))").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 62).contentShape(.rect).accessibilityElement(children: .combine)
    }

    private func row(_ day: SkiDay, found: [(name: String, count: Int)] = []) -> some View {
        Button { model.show(day) } label: { DayRow(day: day, found: found) }
            .buttonStyle(CardButton())
            .contextMenu {
                if !day.legs.isEmpty { Button("Replay", systemImage: "play.fill") { model.show(day); model.open?.wantsReplay = true } }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = day }
            }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "figure.skiing.downhill").font(.system(size: 40, weight: .bold)).foregroundStyle(Color.riding).padding(.top, 24)
            VStack(spacing: 6) {
                Text("No ski days yet").font(.title2.weight(.heavy))
                Text("At the top of your first run, tap the big round button below. Or bring over a day from Slopes: open it there, tap the three dots, then Export As and Slopes File.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button("Import a Day", systemImage: "square.and.arrow.down") { importing = true }.buttonStyle(WideStyle())
            upcoming
        }
    }

    // MARK: Grouping

    private struct Group { var trip: Trip; var named: Bool }

    private func planned(_ t: Trip) -> PlannedTrip? { model.trips.first { p in t.days.contains(where: p.holds) } }

    /// Planned trips first, then days that clearly belong together, and the rest one by one.
    private var groups: [Group] {
        var left = shown, out: [Group] = []
        for p in model.trips {
            let mine = left.filter(p.holds)
            if !mine.isEmpty { out.append(Group(trip: Trip(days: mine), named: true)); left.removeAll(where: p.holds) }
        }
        for t in trips {
            let mine = left.filter { d in t.days.contains { $0.id == d.id } }
            if SeasonSummary.dates(mine) > 1 { out.append(Group(trip: Trip(days: mine), named: true)); left.removeAll { d in mine.contains { $0.id == d.id } } }
        }
        out += left.map { Group(trip: Trip(days: [$0]), named: false) }
        return out.sorted { $0.trip.days.last!.start > $1.trip.days.last!.start }
    }

    /// The season to look back on, from when winter gets going until the lifts have been shut a while.
    private var story: Int? {
        let month = Calendar.current.component(.month, from: .now), season = SeasonSummary.season(at: .now, in: .current)
        return (month == 12 || month <= 6) && model.days.contains(where: { SeasonSummary.season(of: $0) == season }) ? season : nil
    }

    private func seasons(_ days: [SkiDay]) -> [(name: String, year: Int, days: [SkiDay])] {
        let groups = Dictionary(grouping: days, by: SeasonSummary.season)
        return groups.keys.sorted(by: >).map { (SeasonSummary.label($0), $0, groups[$0]!) }
    }
}

/// The way in to the season's story: a groomed slope, still wet with color.
struct YearBanner: View {
    let season: Int
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Time to look back").font(.subheadline.weight(.semibold)).opacity(0.85)
                    Text("Your \(SeasonSummary.label(season)) so far").font(.title3.weight(.heavy))
                }
                Label("Play It Back", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 42).background(.white.opacity(0.2), in: .capsule)
            }
            .foregroundStyle(.white).padding(16)
            .background { Groomed(base: Color(0xC72C3B, 0xB72735), ridge: Color(0xB32231, 0xA31E2C)) }
            .clipShape(.rect(cornerRadius: 22)).contentShape(.rect)
        }
        .buttonStyle(Press())
    }
}

/// A whole card that's a button: it dims a little under the finger and nothing else.
struct CardButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Color.primary).opacity(configuration.isPressed ? 0.55 : 1).contentShape(.rect)
    }
}

/// A field to type in, for pages without a navigation bar.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).submitLabel(.search).autocorrectionDisabled()
            if !text.isEmpty { Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 14).frame(minHeight: 46).background(Color.primary.opacity(0.07), in: .capsule)
    }
}

private struct DayRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    let day: SkiDay
    /// Trails and lifts a search matched, so it's clear why the day is in the list.
    var found: [(name: String, count: Int)] = []
    @State private var shape: DayShape?
    @State private var with: [String] = []

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: -1) {
                Text(part(.dateTime.month(.abbreviated))).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Text(part(.dateTime.day())).font(.title2.weight(.heavy)).monospacedDigit()
            }
            .frame(minWidth: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(day.resort).font(.headline.weight(.bold)).lineLimit(type.isAccessibilitySize ? nil : 1)
                HStack(spacing: 6) {
                    Image(systemName: (day.gear ?? .skis).symbol).imageScale(.small)
                    Text("\(day.runs.count) \(day.runs.count == 1 ? "run" : "runs") | \(Show.height(day.vertical)) | \(Show.span((day.legs.last?.segment.end ?? day.end) - (day.legs.first?.segment.start ?? day.start)))")
                        .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
                    HStack(spacing: -6) { ForEach(with.prefix(3), id: \.self) { Avatar(name: $0, side: 21).background(Color.card, in: .circle) } }
                }
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                if !found.isEmpty { Text(found.prefix(3).map { "\($0.name) \($0.count == 1 ? "once" : "\($0.count) times")" }.joined(separator: ", ")).font(.subheadline.weight(.semibold)) }
            }
            Spacer(minLength: 0)
            if !type.isAccessibilitySize { Group { if let shape { DayDrawing(shape: shape, width: 1.4) } else { Color.clear } }.frame(width: 46, height: 52) }
        }
        .frame(minHeight: 72).contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: day) { shape = await DayShapes.shared.shape(for: day, store: model.store) }
        .task(id: model.friends.names + model.friends.tagged(day)) { with = Array(Set(model.friends.alongside(day, place: model.store.place).map(\.name) + model.friends.tagged(day))).sorted() }
    }

    private func part(_ style: Date.FormatStyle) -> String {
        var style = style
        style.timeZone = day.timeZone
        return Date(timeIntervalSince1970: day.start).formatted(style)
    }
}
