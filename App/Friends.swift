import CoreLocation
import SkiCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A day sent from one phone to another.
    static let skiDay = UTType("local.corduroy.day") ?? .data
    static let slopesDay = UTType("local.corduroy.slopes") ?? .data
    static let gpx = UTType(filenameExtension: "gpx") ?? .xml
}

/// Days friends have sent. They're kept apart from yours, so they never count toward your totals.
@MainActor @Observable final class Friends {
    private(set) var days: [String: [SkiDay]] = [:]
    /// People added to a day by name only.
    private var tags: [String: [String]] = UserDefaults.standard.dictionary(forKey: "rode with") as? [String: [String]] ?? [:]
    @ObservationIgnored private let folder = URL.documentsDirectory.appending(path: "Friends")

    init() {
        for place in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let all = DayStore(folder: place).all()
            if !all.isEmpty { days[place.lastPathComponent] = all }
        }
    }

    func tagged(_ day: SkiDay) -> [String] { tags[day.id.uuidString] ?? [] }
    func tag(_ day: SkiDay, _ people: [String]) {
        tags[day.id.uuidString] = people.isEmpty ? nil : people
        UserDefaults.standard.set(tags, forKey: "rode with")
    }

    var names: [String] { days.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func store(_ name: String) -> DayStore { DayStore(folder: folder.appending(path: name)) }

    /// Who skied a day, when it wasn't you.
    func owner(of day: SkiDay) -> String? { days.first { $0.value.contains { $0.id == day.id } }?.key }

    func add(_ day: SkiDay, track: [TrackPoint], from name: String) throws {
        // The name becomes a folder's.
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).replacing("/", with: "-")
        guard !name.isEmpty, !name.hasPrefix(".") else { return }
        try store(name).save(day, track: track)
        days[name] = store(name).all()
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: name))
        days[name] = nil
    }

    /// Friends who were on the same mountain at the same time.
    func alongside(_ day: SkiDay, place: (SkiDay) -> Coordinate?) -> [(name: String, day: SkiDay)] {
        names.flatMap { name in (days[name] ?? []).filter { $0.start < day.end && $0.end > day.start }.map { (name, $0) } }.filter { _, theirs in
            theirs.resort == day.resort || { if let a = place(theirs), let b = place(day) { Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude) < 15_000 } else { false } }()
        }
    }
}

extension AppModel {
    /// What friends see when you send them a day.
    static var myName: String {
        get { UserDefaults.standard.string(forKey: "my name") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "my name") }
    }

    /// A day with its track, wherever it's kept.
    func track(for day: SkiDay) -> @Sendable () -> [TrackPoint] {
        let store = friends.owner(of: day).map(friends.store) ?? store
        return { store.track(for: day) }
    }

    /// Reads a friend's day from any file we know. Returns the name inside it, when there is one.
    func readFriend(_ url: URL) async throws -> (name: String?, day: SkiDay, track: [TrackPoint]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        if let sent = try? SentDay(data) { return (sent.name.isEmpty ? nil : sent.name, sent.day, sent.points) }
        if let file = try? SlopesFile(data: data) { let track = file.raw.alongSlope(); return (nil, await Task.detached { SkiDay(resort: file.resort, track: track, secondsFromGMT: file.secondsFromGMT) }.value, track) }
        guard let recording = try MapFile.read(data).recordings.first, let first = recording.track.first else { throw MapFile.Problem.empty }
        let track = recording.track.alongSlope(), map = await library.map(around: track), zone = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: first.time))
        return (nil, await Task.detached { SkiDay(resort: map?.name ?? recording.name, track: track, secondsFromGMT: zone, map: map) }.value, track)
    }

    /// Your day as a file another phone with this app can open.
    func sendable(_ day: SkiDay, track: [TrackPoint]) -> URL? {
        let file = URL.temporaryDirectory.appending(path: "\(day.resort.replacing("/", with: "-")) \(Show.shortDate(day)).corduroy")
        return (try? SentDay(name: Self.myName, day: day, track: track).data().write(to: file, options: .atomic)).map { file }
    }
}

/// A person as their initials.
struct Avatar: View {
    let name: String
    var side: CGFloat = 46
    var mine = false

    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        Group { if letters.isEmpty { Image(systemName: "person.fill") } else { Text(letters) } }
            .font(.system(size: side * 0.36, weight: .bold)).foregroundStyle(mine ? AnyShapeStyle(Color("AccentColor")) : AnyShapeStyle(Color.primary))
            .frame(width: side, height: side).background(mine ? AnyShapeStyle(Color("AccentColor").opacity(0.14)) : AnyShapeStyle(Color.primary.opacity(0.08)), in: .circle)
            .accessibilityLabel(name.isEmpty ? "You" : name)
    }
}

struct FriendsView: View {
    enum Measure: String, CaseIterable { case vertical = "Vertical", runs = "Runs", distance = "Distance", speed = "Top Speed" }
    enum Span: String, CaseIterable { case week = "7 Days", season = "Season", all = "All" }

    @Environment(AppModel.self) private var model
    @State private var measure = Measure.vertical
    @State private var span = Span.season
    @State private var importing = false
    /// A file that didn't say who it's from.
    @State private var unnamed: (day: SkiDay, track: [TrackPoint])?
    @State private var name = ""
    @State private var spotting = false
    @State private var leaving: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Add a Friend’s Day", systemImage: "person.badge.plus") { importing = true }.buttonStyle(RoundStyle())
                Text("Friends").font(.title.weight(.heavy)).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                Button { model.modal = .settings } label: { Avatar(name: AppModel.myName) }.buttonStyle(Press()).accessibilityLabel("Settings")
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    board
                    together
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Meet Up").font(.title2.weight(.heavy))
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Send where you are, or put a friend’s spot on the mountain. Any phone can open what you send.").font(.subheadline).foregroundStyle(.secondary)
                            SendSpot()
                            Button("Show a Friend’s Spot", systemImage: "mappin.and.ellipse") { spotting = true }.buttonStyle(WideStyle())
                        }
                        .cardBox()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Swap Days").font(.title2.weight(.heavy))
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Ask a friend for their day, as a file from Corduroy, a Slopes file or a GPX. You can then race their runs against yours. AirDrop works on the lift, without a signal.").font(.subheadline).foregroundStyle(.secondary)
                            Button("Add a Friend’s Day", systemImage: "square.and.arrow.down") { importing = true }.buttonStyle(WideStyle())
                            if let day = model.days.first { SendDay(day: day) }
                        }
                        .cardBox()
                    }
                    Text("There’s no account and no server, so friends don’t show up live. Everything here came from a file someone sent you.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.page)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.skiDay, .slopesDay, .gpx], allowsMultipleSelection: false) { result in
            guard case .success(let files) = result, let file = files.first else { return }
            Task { await bring(file) }
        }
        .alert("Who skied this?", isPresented: Binding(get: { unnamed != nil }, set: { if !$0 { unnamed = nil } })) {
            TextField("Their name", text: $name)
            Button("Add") { if let u = unnamed { save(u.day, u.track, name) }; name = "" }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) { name = "" }
        } message: { Text(unnamed.map { "\($0.day.resort), \(Show.date($0.day))" } ?? "") }
        .alert("Remove \(leaving ?? "")?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { who in
            Button("Remove", role: .destructive) { withAnimation { model.friends.remove(who) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The days they sent you will be gone from this phone.") }
        .sheet(isPresented: $spotting) { FindSpot() }
    }

    private func bring(_ file: URL) async {
        do {
            let read = try await model.readFriend(file)
            if let name = read.name { save(read.day, read.track, name) } else { unnamed = (read.day, read.track) }
        } catch { model.problem = "“\(file.lastPathComponent)” couldn’t be read as a ski day." }
    }

    private func save(_ day: SkiDay, _ track: [TrackPoint], _ who: String) {
        do { try withAnimation { try model.friends.add(day, track: track, from: who) } } catch { model.problem = "The day couldn’t be saved. Free up some space and try again." }
    }

    // MARK: Who's ahead

    private func value(_ days: [SkiDay]) -> Double {
        let s = SeasonSummary(days)
        return switch measure { case .vertical: s.vertical; case .runs: Double(s.runs); case .distance: s.distance; case .speed: s.topSpeed }
    }

    private func words(_ v: Double) -> String {
        switch measure { case .vertical: Show.height(v); case .runs: Int(v).formatted(); case .distance: Show.distance(v); case .speed: Show.speed(v) }
    }

    private func counted(_ days: [SkiDay]) -> [SkiDay] {
        switch span {
        case .all: days
        case .season: days.filter { SeasonSummary.season(of: $0) == SeasonSummary.season(at: .now, in: .current) }
        case .week: days.filter { $0.end > Date.now.timeIntervalSince1970 - 7 * 86_400 }
        }
    }

    private var board: some View {
        let mine = AppModel.myName.isEmpty ? "You" : AppModel.myName
        let all = ([(mine, value(counted(model.days)), true)] + model.friends.names.map { ($0, value(counted(model.friends.days[$0] ?? [])), false) }).sorted { $0.1 > $1.1 }
        let best = max(1e-6, all.map(\.1).max() ?? 1)
        return VStack(alignment: .leading, spacing: 14) {
            Pills(options: Span.allCases.map { ($0, $0.rawValue) }, selection: $span)
            VStack(spacing: 0) {
                HStack {
                    Text("Leaderboard").font(.headline.weight(.bold))
                    Spacer()
                    Menu { Picker("Measure", selection: $measure.animation(.smooth)) { ForEach(Measure.allCases, id: \.self) { Text($0.rawValue).tag($0) } } } label: {
                        HStack(spacing: 4) { Text(measure.rawValue); Image(systemName: "chevron.up.chevron.down").imageScale(.small) }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                }
                ForEach(Array(all.enumerated()), id: \.element.0) { i, row in
                    Divider()
                    HStack(spacing: 12) {
                        Text("\(i + 1)").font(.headline.weight(.heavy)).monospacedDigit().foregroundStyle(i == 0 && row.1 > 0 ? Color.riding : .secondary).frame(width: 22)
                        Avatar(name: row.0, side: 38, mine: row.2)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack { Text(row.0).font(.headline).lineLimit(1); Spacer(); Amount(text: words(row.1), style: .headline) }
                            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 5)
                                .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(row.2 ? Color.accentColor : .riding).frame(width: row.1 > 0 ? max(5, g.size.width * row.1 / best) : 0) } }
                        }
                    }
                    .frame(minHeight: 60).contentShape(.rect)
                    .contextMenu { if !row.2 { Button("Remove \(row.0)", systemImage: "trash", role: .destructive) { leaving = row.0 } } }
                    .accessibilityElement(children: .combine)
                }
                if all.count == 1 { Text("Add a friend’s day to see who’s ahead.").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12) }
            }
            .cardBox(14)
        }
    }

    @ViewBuilder private var together: some View {
        let shared = model.days.prefix(40).compactMap { day in
            let with = model.friends.alongside(day, place: model.store.place)
            return with.isEmpty ? nil : (day: day, with: with)
        }
        if !shared.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Days Together").font(.title2.weight(.heavy))
                VStack(spacing: 0) {
                    ForEach(shared, id: \.day.id) { s in
                        Button { model.show(s.day) } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: -10) { ForEach(s.with.prefix(3), id: \.day.id) { Avatar(name: $0.name, side: 34).background(Color.card, in: .circle) } }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.with.map(\.name).formatted()).font(.headline).lineLimit(1)
                                    Text("\(s.day.resort), \(Show.shortDate(s.day))").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .frame(minHeight: 60).contentShape(.rect)
                        }
                        .buttonStyle(CardButton())
                        if s.day.id != shared.last?.day.id { Divider() }
                    }
                }
                .padding(.horizontal, 14).background(Color.card, in: .rect(cornerRadius: 22))
            }
        }
    }
}

/// Sends one of your days as a file.
struct SendDay: View {
    @Environment(AppModel.self) private var model
    let day: SkiDay
    @State private var file: URL?

    var body: some View {
        Group {
            if let file { ShareLink(item: file) { Label("Send My Day, \(Show.shortDate(day))", systemImage: "paperplane.fill") }.buttonStyle(WideStyle()) }
            else { Button("Send My Day", systemImage: "paperplane.fill") {}.buttonStyle(WideStyle()).disabled(true) }
        }
        .task(id: day) {
            let read = model.track(for: day), track = await Task.detached { read() }.value
            file = model.sendable(day, track: track)
        }
    }
}

/// Your spot as a message anyone can open in a map.
struct SendSpot: View {
    @Environment(AppModel.self) private var model
    @State private var found: (place: Coordinate, at: Date)?
    @State private var asking = false
    @State private var refused = false

    var body: some View {
        // An old spot would send people to the wrong place, so it's only offered while it's new.
        TimelineView(.periodic(from: .now, by: 15)) { _ in VStack(alignment: .leading, spacing: 8) {
            if let here { ShareLink(item: Self.words(here, on: model.mountain.map)) { Label("Send My Spot", systemImage: "location.fill") }.buttonStyle(WideStyle()) }
            else {
                Button(asking ? "Finding You" : "Find My Spot to Send", systemImage: "location.fill") { Task { await find() } }.buttonStyle(WideStyle()).disabled(asking)
                if refused { Text("Your location couldn’t be read. Check that Corduroy may use it, in Settings under Privacy and Security.").font(.footnote).foregroundStyle(.secondary) }
            }
        } }
    }

    private var here: Coordinate? {
        if model.recorder.phase == .recording, let p = model.recorder.track.last, Date.now.timeIntervalSince1970 - p.time < 120 { return Coordinate(p.latitude, p.longitude) }
        return found.flatMap { $0.at.timeIntervalSinceNow > -120 ? $0.place : nil }
    }

    private func find() async {
        asking = true; refused = false
        defer { asking = false }
        let manager = CLLocationManager()
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        let limit = Date.now.addingTimeInterval(15)
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let c = update.location, c.horizontalAccuracy >= 0, c.horizontalAccuracy < 60, c.timestamp.timeIntervalSinceNow > -30 { found = (Coordinate(c.coordinate.latitude, c.coordinate.longitude), .now); return }
                if update.authorizationDenied || .now > limit { break }
            }
        } catch {}
        refused = true
    }

    /// A message anyone can open, with the trail you're on when there is one.
    static func words(_ c: Coordinate, on map: ResortMap?) -> String {
        let at = String(format: "%.5f,%.5f", c.latitude, c.longitude)
        var near: (name: String, away: Double)?
        for t in map?.trails ?? [] {
            guard let name = t.name else { continue }
            for p in t.path {
                let away = Geo.distance(p.latitude, p.longitude, c.latitude, c.longitude)
                if away < near?.away ?? 120 { near = (name, away) }
            }
        }
        let place = near.map { "near " + $0.name } ?? "here", now = Date.now.formatted(date: .omitted, time: .shortened)
        return "I’m \(place), at \(now): https://maps.apple.com/?ll=\(at)&q=\(at)"
    }
}

/// Finding each other, from the recording screen.
struct MeetSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var spotting = false

    var body: some View {
        let spots = model.saved.filter { $0.collection == "Friends" }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(title: "Friends", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
                ForEach(spots) { s in
                    Button { (model.mountain.pick, model.mountain.focus) = (.saved(s.id), s.path[0]); dismiss() } label: {
                        HStack(spacing: 12) {
                            Avatar(name: s.name, side: 40)
                            VStack(alignment: .leading, spacing: 1) { Text(s.name).font(.headline).foregroundStyle(Color.primary); Text(s.notes).font(.subheadline).foregroundStyle(.secondary) }
                            Spacer()
                            if let p = model.recorder.track.last { Text("\(Show.distance(Geo.distance(p.latitude, p.longitude, s.path[0].latitude, s.path[0].longitude))) away").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .cardBox(12)
                    }
                    .buttonStyle(CardButton())
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Send where you are, or put a friend’s spot on the mountain. Any phone can open what you send.").font(.subheadline).foregroundStyle(.secondary)
                    SendSpot()
                    Button("Show a Friend’s Spot", systemImage: "mappin.and.ellipse") { spotting = true }.buttonStyle(WideStyle())
                }
                .cardBox()
            }
            .padding(16)
        }
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .sheet(isPresented: $spotting) { FindSpot() }
    }
}

/// Turns a message with a map link or two numbers into a pin on the mountain.
private struct FindSpot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var who = ""

    var body: some View {
        let spot = Self.spot(in: text)
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Friend’s Spot", detail: nil, close: { dismiss() }) {
                Button("Show", systemImage: "checkmark") { if let spot { show(spot) } }.buttonStyle(RoundStyle()).disabled(spot == nil)
            }
            VStack(spacing: 0) {
                TextField("Who is it?", text: $who).frame(minHeight: 50)
                Divider()
                TextField("Paste their message or map link", text: $text, axis: .vertical).lineLimit(3...6).padding(.vertical, 14)
            }
            .cardBox(14)
            PasteButton(payloadType: String.self) { all in text = all.first ?? "" }.buttonBorderShape(.capsule)
            Text(spot.map { "Found \(String(format: "%.5f, %.5f", $0.latitude, $0.longitude))." } ?? (text.isEmpty ? "Works with Apple Maps and Google Maps links, or a latitude and longitude." : "There’s no place in that text.")).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(16).padding(.top, 2).background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func show(_ c: Coordinate) {
        let name = who.trimmingCharacters(in: .whitespaces), item = SavedItem(name: name.isEmpty ? "Friend" : name, notes: "At \(Date.now.formatted(date: .omitted, time: .shortened))", shape: .place, path: [c], collection: "Friends")
        model.saved.removeAll { $0.collection == "Friends" && $0.name == item.name }
        model.saved.append(item)
        dismiss()
        Task {
            await model.mountain.show(ResortPlace(name: item.name, place: c, zone: nil), library: model.library)
            (model.mountain.pick, model.mountain.focus) = (.saved(item.id), c)
        }
    }

    static func spot(in text: String) -> Coordinate? {
        for found in text.matches(of: /(-?\d{1,2}\.\d{3,})\s*(?:,|%2C|\s)\s*(-?\d{1,3}\.\d{3,})/) {
            if let a = Double(found.1), let b = Double(found.2), abs(a) <= 90, abs(b) <= 180 { return Coordinate(a, b) }
        }
        return nil
    }
}

// MARK: On a day

/// Who else was there, and who came out ahead.
struct RodeWith: View {
    enum Measure: String, CaseIterable { case vertical = "Vertical", runs = "Runs", time = "Time on Runs" }

    @Environment(AppModel.self) private var model
    let day: SkiDay
    @State private var measure = Measure.vertical
    @State private var tagging = false
    @State private var name = ""

    var body: some View {
        let with = model.friends.alongside(day, place: model.store.place), tagged = model.friends.tagged(day).filter { who in !with.contains { $0.name == who } }
        VStack(alignment: .leading, spacing: 14) {
            Text("Rode With").font(.title3.weight(.heavy))
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(with, id: \.day.id) { person($0.name) }
                    ForEach(tagged, id: \.self) { who in person(who).contextMenu { Button("Remove \(who)", systemImage: "person.badge.minus", role: .destructive) { withAnimation { model.friends.tag(day, tagged.filter { $0 != who }) } } } }
                    Menu {
                        Button("Add a Name", systemImage: "person.badge.plus") { tagging = true }
                        Button("Add Their Day From a File", systemImage: "square.and.arrow.down") { model.tab = .friends; model.close() }
                    } label: {
                        VStack(spacing: 6) { Image(systemName: "person.badge.plus").font(.headline).foregroundStyle(Color.accentColor).frame(width: 52, height: 52).background(Color.accentColor.opacity(0.13), in: .circle); Text("Add").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor) }
                    }
                    .buttonStyle(Press())
                }
            }
            .scrollIndicators(.hidden)
            if !with.isEmpty {
                Divider()
                Pills(options: Measure.allCases.map { ($0, $0.rawValue) }, selection: $measure)
                let mine = AppModel.myName.isEmpty ? "You" : AppModel.myName
                let all = ([(mine, day)] + with.map { ($0.name, $0.day) }).sorted { value($0.1) > value($1.1) }
                VStack(spacing: 0) {
                    ForEach(Array(all.enumerated()), id: \.offset) { i, row in
                        if i > 0 { Divider() }
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.headline.weight(.heavy)).monospacedDigit().foregroundStyle(i == 0 ? Color.riding : .secondary).frame(width: 20)
                            Avatar(name: row.0, side: 34, mine: row.1.id == day.id)
                            Text(row.0).font(.headline).lineLimit(1)
                            Spacer()
                            Amount(text: words(row.1), style: .headline)
                        }
                        .frame(minHeight: 50).accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .cardBox()
        .alert("Who was there?", isPresented: $tagging) {
            TextField("Name", text: $name)
            Button("Add") { let who = name.trimmingCharacters(in: .whitespaces); if !who.isEmpty { withAnimation { model.friends.tag(day, model.friends.tagged(day).filter { $0 != who } + [who]) } }; name = "" }
            Button("Cancel", role: .cancel) { name = "" }
        }
    }

    private func person(_ who: String) -> some View { VStack(spacing: 6) { Avatar(name: who, side: 52); Text(who).font(.footnote.weight(.semibold)).lineLimit(1) }.frame(minWidth: 56) }
    private func value(_ d: SkiDay) -> Double { switch measure { case .vertical: d.vertical; case .runs: Double(d.runs.count); case .time: d.skiingTime } }
    private func words(_ d: SkiDay) -> String { switch measure { case .vertical: Show.height(d.vertical); case .runs: d.runs.count.formatted(); case .time: Show.span(d.skiingTime) } }
}
