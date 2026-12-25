import Charts
import PDFKit
import PhotosUI
import SkiCore
import SwiftUI
import UniformTypeIdentifiers

/// Everything about one resort: snow, what it's like underfoot, how the mountain is built, and who to call.
struct ResortPage: View {
    @Environment(AppModel.self) private var model
    let place: ResortPlace
    @State private var detent = Stage.half
    @State private var looking = false
    @State private var checklist = false
    @State private var paper = false
    @State private var offline = false
    @State private var skied: Set<String> = []
    /// Days skied here, whatever name they were saved under.
    @State private var near: Set<UUID> = []

    private var m: Mountain { model.mountain }
    /// The mountain behind is this one, and it's ready.
    private var here: Bool { m.ground?.holds(place.place) == true }
    private var kept: Bool { model.favorites.contains { $0.near(place) } }
    private var c: Conditions { model.conditions(place) }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: place.name, detail: c.region, close: { model.leaveResort() }) {
                Button(kept ? "Remove from Guide" : "Add to Guide", systemImage: kept ? "star.fill" : "star") {
                    withAnimation(.snappy) { if kept { model.favorites.removeAll { $0.near(place) } } else { model.favorites.append(place) } }
                }
                .buttonStyle(RoundStyle()).contentTransition(.symbolEffect(.replace)).sensoryFeedback(.selection, trigger: kept)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 20) {
                    tiles
                    if !stats.isEmpty { StatStrip(stats: stats, counts: true).frame(maxWidth: .infinity, alignment: .leading) }
                    SnowCards(conditions: c)
                    if here, m.map != nil { OpenCard(mountain: m) }
                    DangerCard(conditions: c)
                    if here, let map = m.map, let ground = m.ground {
                        PitchCard(map: map, ground: ground)
                        SunCard(mountain: m) { model.leaveResort() }
                    }
                    TypicalDay(days: mine)
                    buttons
                    Text("Trails and lifts © OpenStreetMap contributors. Terrain © Mapterhorn. Forest © ESA WorldCover.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .refreshable { await c.load(place, library: model.library) }
        }
        .background(Color.page)
        .modifier(Riding(detents: [Stage.low, Stage.half, .large], detent: $detent))
        .fullScreenCover(isPresented: $looking) { if let map = m.map, let ground = m.ground { PeakFinder(map: map, ground: ground, here: model.recorder.track.last.map { Coordinate($0.latitude, $0.longitude) }) } }
        .fullScreenCover(isPresented: $paper) { PaperMap(place: place) }
        .sheet(isPresented: $offline) { OfflineSheet(place: place, ready: here) }
        .sheet(isPresented: $checklist) { NavigationStack { TrailChecklist(resort: place, skied: skied).toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { checklist = false } } } } }
        .task(id: model.days.count) { near = await model.near(place); skied = await model.skied(at: place) }
        .task { await c.load(place, library: model.library) }
        #if DEBUG
        .task { if let also = model.also { try? await Task.sleep(for: .seconds(3)); model.also = nil; (paper, offline, detent) = (also == "paper", also == "offline", also == "large" ? .large : detent) } }
        #endif
    }

    private var tiles: some View {
        HStack(spacing: 10) {
            Button("Explore", systemImage: "magnifyingglass") { model.modal = .search }.buttonStyle(TileStyle(main: true)).disabled(!here)
            Button("Paper Map", systemImage: "map") { paper = true }.buttonStyle(TileStyle())
            Button(here ? "Offline" : m.loading ? "Saving" : "Offline", systemImage: here ? "checkmark.circle.fill" : "arrow.down.circle") { offline = true }.buttonStyle(TileStyle())
            Menu {
                Button("Trails Left", systemImage: "checklist") { checklist = true }.disabled(!here)
                Button("Names Through the Camera", systemImage: "camera.viewfinder") { looking = true }.disabled(!here)
                Button("Plan a Trip", systemImage: "suitcase") { model.modal = .add }
                Divider()
                ShareLink("Share Conditions", item: summary)
            } label: { Image(systemName: "ellipsis").font(.title3.weight(.bold)) }
                .buttonStyle(TileStyle()).frame(width: 56).accessibilityLabel("More")
        }
    }

    private var mine: [SkiDay] { model.days.filter { $0.resort == place.name || near.contains($0.id) || (here && $0.resort == m.map?.name) } }

    private var stats: [Stat] {
        var all: [Stat] = []
        if here, let status = m.status {
            let named = Set(m.map?.trails.compactMap(\.name) ?? []), open = status.trails.values.filter { $0.state == .open }.count
            if m.report != nil, !named.isEmpty { all.append(Stat(value: "\(Int((Double(open) / Double(named.count) * 100).rounded()))%", name: "open", symbol: "checkmark", tint: OpenState.open.color)) }
            else if open > 0 { all.append(Stat(value: "\(open)", name: "marked open", symbol: "checkmark", tint: OpenState.open.color)) }
        }
        if !mine.isEmpty { all.append(Stat(value: "\(mine.count) \(mine.count == 1 ? "day" : "days")", name: "recorded", symbol: "calendar")) }
        let ends = c.forecast.map { ($0.value.base.elevation, $0.value.summit.elevation) }
        if let (base, top) = ends, top > base { all.append(Stat(value: Show.height(top - base), name: "vertical", symbol: "arrow.down")) }
        if here, let map = m.map {
            all.append(Stat(value: "\(Set(map.trails.compactMap(\.name)).count)", name: "trails", symbol: "number"))
            all.append(Stat(value: "\(map.lifts.count)", name: "lifts", symbol: "cablecar.fill"))
        }
        if let (base, top) = ends, top > base {
            all.append(Stat(value: Show.height(base), name: "base", symbol: "arrow.down.to.line"))
            all.append(Stat(value: Show.height(top), name: "summit", symbol: "mountain.2.fill"))
        }
        if here, let map = m.map {
            let long = map.trails.filter { !$0.isArea }.reduce(0.0) { sum, t in sum + zip(t.path, t.path.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.latitude, $1.0.longitude, $1.1.latitude, $1.1.longitude) } }
            all.append(Stat(value: Show.distance(long), name: "of trails", symbol: "arrow.right"))
        }
        return all
    }

    private var summary: String {
        var lines = [place.name]
        if let f = c.forecast {
            let top = f.value.summit, clock = Clock(f.value.timeZone)
            let fallen = top.past(7).compactMap { $0.total?.expected }.reduce(0, +)
            lines.append("\(Show.fall(fallen)) of snow in the last 7 days")
            for d in top.upcoming(3) { lines.append("\(clock.name(d)): \(Show.fall(d.total?.expected ?? 0)), \(d.coldest.map(Show.degrees) ?? "–") to \(d.warmest.map(Show.degrees) ?? "–")") }
            lines.append(SnowForecast.credit)
        }
        return lines.joined(separator: "\n")
    }

    /// Season passes that work at a resort. Only the ones checked by hand are here.
    private static let passes: [(place: Coordinate, names: [String])] = [
        (Coordinate(46.2096, -74.5853), ["Ikon Pass", "Ikon Base Pass", "Ikon Session Pass"]),
    ]

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            if let taken = Self.passes.first(where: { Geo.distance($0.place.latitude, $0.place.longitude, place.place.latitude, place.place.longitude) < 8000 })?.names {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Passes That Work Here").font(.headline)
                    ForEach(taken, id: \.self) { Label($0, systemImage: "ticket").font(.subheadline) }
                    Text("Some have days they don’t cover.").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).cardBox().padding(.bottom, 6)
            }
            if here, let site = m.map?.areas.first(where: { $0.name == m.map?.name })?.website ?? m.map?.areas.lazy.compactMap(\.website).first, let url = URL(string: site), ["http", "https"].contains(url.scheme) {
                Link(destination: url) { VStack(spacing: 1) { Label("Visit Web Site", systemImage: "safari"); Text(url.host() ?? site).font(.footnote).opacity(0.8) } }.buttonStyle(WideStyle())
            }
            Button { model.modal = .patrol } label: { VStack(spacing: 1) { Label("Call Ski Patrol", systemImage: "phone.fill"); if let n = PatrolSheet.number(at: place.place) { Text("\(n.prefix(2)) \(n.dropFirst(2).prefix(3))-\(n.dropFirst(5).prefix(3))-\(n.dropFirst(8))").font(.footnote).monospacedDigit().opacity(0.8) } } }.buttonStyle(WideStyle(tint: .riding))
            if let fix = URL(string: "https://www.openstreetmap.org/edit#map=15/\(String(format: "%.4f/%.4f", place.place.latitude, place.place.longitude))") {
                Link(destination: fix) { Label("Fix Something on the Map", systemImage: "pencil") }.buttonStyle(WideStyle())
            }
        }
    }
}

// MARK: Snow

extension SnowSurface.Kind {
    var title: String { switch self { case .icy: "Icy"; case .firm: "Firm"; case .soft: "Soft"; case .wet: "Wet" } }
    /// Cold to warm. Never the green, blue and black of the trail signs.
    var tint: Color { switch self { case .icy: Color(0x3C6E8F, 0x9CCBE8); case .firm: Color(0x5B6670, 0xB4BEC8); case .soft: Color.accentColor; case .wet: .caution } }
}

extension Color {
    /// Something to plan around: a thaw, wind, thin cover.
    static let caution = Color(0x9A5B00, 0xF0B04A)
}

/// Seven days of snow: two gone by, today, and four to come.
struct SnowWeek: View {
    let conditions: Conditions

    var body: some View {
        if let f = conditions.forecast?.value {
            let all = f.summit.days, today = all.firstIndex { $0.end > .now } ?? 0
            let shown = Array(all[max(0, today - 2)..<min(all.count, max(0, today - 2) + 7)])
            let most = max(0.05, shown.compactMap { $0.total.map { max($0.expected, $0.high ?? 0) } }.max() ?? 0), clock = Clock(f.timeZone)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(shown) { d in day(d, today: d.day == all[today].day, most, clock) }
            }
        } else if conditions.failed {
            Text("No forecast right now.").font(.subheadline).foregroundStyle(.secondary)
        } else { ProgressView().frame(maxWidth: .infinity, minHeight: 96) }
    }

    private func day(_ d: SnowDay, today: Bool, _ most: Double, _ clock: Clock) -> some View {
        let tall = 40.0, snow = d.total?.expected ?? 0
        return VStack(spacing: 4) {
            Text("\(Int(Show.snowNumber(snow).rounded()))").font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(snow >= 0.005 ? .primary : .tertiary)
            ZStack(alignment: .bottom) {
                Color.clear
                if let low = d.total?.low, let high = d.total?.high, high >= 0.005 {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.12)).frame(width: 24, height: max(2, (high - low) / most * tall)).offset(y: -low / most * tall)
                }
                Rectangle().fill(Color.accentColor).frame(width: 12, height: snow >= 0.005 ? max(2, snow / most * tall) : 0)
                Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
            }
            .frame(height: tall)
            Text(clock.text(d.liftsOpen, .dateTime.weekday(.narrow))).font(.caption.weight(today ? .heavy : .medium)).foregroundStyle(today ? .primary : .secondary)
            HStack(spacing: 1) {
                ForEach(d.callouts.filter { d.end > .now || $0 == .overnightFreeze && today }, id: \.self) { Image(systemName: $0.symbol) }
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.caution).frame(height: 14)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 5)
        .background(today ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 9))
        .accessibilityElement().accessibilityLabel("\(clock.name(d)), \(Show.fall(snow))")
    }
}

extension SnowDay.Callout {
    var symbol: String { switch self { case .overnightFreeze: "thermometer.snowflake"; case .daytimeThaw: "thermometer.sun.fill"; case .strongGusts: "wind" } }
}

/// The forecast, what stands out in it, how it rides, and the last month.
struct SnowCards: View {
    let conditions: Conditions
    @State private var atTop = true

    var body: some View {
        if let f = conditions.forecast {
            let height = atTop ? f.value.summit : f.value.base, clock = Clock(f.value.timeZone)
            let hours = (atTop ? conditions.hours?.top : conditions.hours?.base) ?? []
            VStack(spacing: 16) {
                if f.value.summit.elevation - f.value.base.elevation > 50 {
                    Pills(options: [(true, "Summit"), (false, "Base")], selection: $atTop)
                }
                NextDays(days: Array(height.upcoming(3)), hours: hours, clock: clock)
                Notices(conditions: conditions, clock: clock)
                Outlook(days: height.upcoming(10), past: height.past(7), hours: hours, clock: clock)
                Underfoot(days: conditions.surfaces(top: atTop), clock: clock)
                Month(days: height.past(30), clock: clock)
                HStack {
                    Link(SnowForecast.credit, destination: SnowForecast.creditLink).lineLimit(2).layoutPriority(1)
                    Spacer()
                    Text(f.problem == nil ? "Updated \(f.fetched.formatted(.relative(presentation: .named)))" : "From \(f.fetched.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                }
                .font(.footnote).padding(.horizontal, 4)
            }
        } else if conditions.failed {
            Text("The forecast couldn’t be reached. Recording still works without a signal.").font(.subheadline).foregroundStyle(.secondary).cardBox()
        } else { ProgressView().frame(maxWidth: .infinity, minHeight: 180).cardBox() }
    }
}

/// The few things worth knowing before you go, as pills.
private struct Notices: View {
    let conditions: Conditions
    let clock: Clock

    private struct Notice: Identifiable { var words: String; var symbol: String; var warns: Bool; var id: String { words } }

    var body: some View {
        let all = notices
        if !all.isEmpty {
            VStack(spacing: 8) {
                ForEach(all) { n in
                    HStack(spacing: 10) {
                        Image(systemName: n.symbol).font(.subheadline.weight(.bold)).frame(width: 22)
                        Text(n.words).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(n.warns ? Color.caution : .accentColor).padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 40)
                    .background((n.warns ? Color.caution : .accentColor).opacity(0.13), in: .rect(cornerRadius: 20))
                }
            }
        }
    }

    private var notices: [Notice] {
        guard let f = conditions.forecast?.value else { return [] }
        var out: [Notice] = []
        let past = f.summit.past(7), ahead = f.summit.upcoming(4)
        if let big = past.filter({ ($0.total?.expected ?? 0) >= 0.05 }).max(by: { $0.total!.expected < $1.total!.expected }) {
            let ago = clock.ago(big)
            out.append(Notice(words: "\(Show.fall(big.total!.expected)) of new snow \(ago <= 0 ? "today" : ago == 1 ? "yesterday" : "\(ago) days ago")", symbol: "snowflake", warns: false))
        }
        if let next = ahead.first(where: { ($0.total?.expected ?? 0) >= 0.05 }) { out.append(Notice(words: "\(Show.fall(next.total!.expected)) coming \(clock.name(next, midway: true))", symbol: "cloud.snow.fill", warns: false)) }
        // From four o'clock, when the lifts stop, the next day is what matters.
        if let today = ahead.first {
            let now = clock.ago(today) >= 0, day = clock.name(today, midway: true)
            if let low = f.base.upcoming(1).first, low.callouts.contains(.daytimeThaw), !today.callouts.contains(.daytimeThaw) { out.append(Notice(words: now ? "Thawing at the base, cold up top" : "Thawing at the base \(day), cold up top", symbol: "thermometer.sun.fill", warns: true)) }
            else if today.callouts.contains(.daytimeThaw) { out.append(Notice(words: now ? "Thawing all the way up" : "Thawing all the way up \(day)", symbol: "thermometer.sun.fill", warns: true)) }
            if today.callouts.contains(.overnightFreeze) { out.append(Notice(words: now ? "Froze overnight after a thaw, so the first runs are firm" : "Freezing overnight after a thaw, so the first runs \(day) will be firm", symbol: "thermometer.snowflake", warns: true)) }
            if today.callouts.contains(.strongGusts), let g = today.gust { out.append(Notice(words: "Gusts to \(Show.speed(g))\(now ? "" : " " + day), so lifts may slow or stop", symbol: "wind", warns: true)) }
            else if let windy = ahead.dropFirst().first(where: { $0.callouts.contains(.strongGusts) }), let g = windy.gust { out.append(Notice(words: "Gusts to \(Show.speed(g)) \(clock.name(windy, midway: true))", symbol: "wind", warns: true)) }
        }
        return Array(out.prefix(4))
    }
}

/// A card that opens up when it's tapped.
struct Fold<Mark: View, Inside: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var mark: Mark
    @ViewBuilder var inside: Inside
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { withAnimation(.smooth(duration: 0.35)) { open.toggle() } } label: {
                HStack(spacing: 14) {
                    mark.frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 1) { Text(title).font(.headline.weight(.bold)); Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(CardButton()).accessibilityHint(open ? "Closes" : "Shows more")
            if open { inside.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .cardBox().clipped()
        .sensoryFeedback(.selection, trigger: open)
    }
}

/// How the snow probably feels, and where it's heading.
private struct Underfoot: View {
    let days: [(day: SnowDay, surface: SnowSurface)]
    let clock: Clock

    var body: some View {
        if let i = days.firstIndex(where: { $0.day.end > .now }) {
            let now = days[i].surface, next = days[i...].dropFirst().prefix(5)
            Fold(title: "How it Rides", detail: now.kind == .icy ? "Hard, icy patches" : now.kind == .firm ? "Firm underfoot" : now.kind == .soft ? "Soft underfoot" : "Wet and heavy") {
                Image(systemName: now.kind == .wet ? "drop.fill" : now.kind == .soft ? "snowflake" : "equal").font(.headline).foregroundStyle(now.kind.tint).frame(width: 40, height: 40).background(now.kind.tint.opacity(0.14), in: .circle)
            } inside: {
                VStack(alignment: .leading, spacing: 14) {
                    Text(words(now, Array(next))).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 6) {
                        GeometryReader { box in
                            let wide = box.size.width - 20
                            Capsule().fill(Color.well).overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }.frame(height: 14).frame(maxHeight: .infinity)
                            ForEach(Array(next.enumerated()), id: \.offset) { n, d in
                                Circle().fill(Color.accentColor.opacity(0.55 - Double(n) * 0.09)).frame(width: 9, height: 9).position(x: 10 + wide * d.surface.place, y: box.size.height / 2)
                            }
                            Circle().fill(Color.accentColor).overlay { Circle().strokeBorder(Color.card, lineWidth: 2.5) }.frame(width: 20, height: 20).position(x: 10 + wide * now.place, y: box.size.height / 2)
                        }
                        .frame(height: 22)
                        HStack { Text("Icy"); Spacer(); Text("Firm"); Spacer(); Text("Soft"); Spacer(); Text("Wet") }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)
                    Text("The big dot is \(clock.name(days[i].day, midway: true)), the smaller ones the days after. Worked out from the weather alone. Snowmaking and grooming change it.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func words(_ s: SnowSurface, _ ahead: [(day: SnowDay, surface: SnowSurface)]) -> String {
        let next = ahead.map(\.surface)
        var out: String
        if let thaw = s.thaw {
            let ago = clock.name(thaw) == "Today" ? "today" : clock.text(thaw.liftsOpen, .dateTime.weekday(.wide).month(.abbreviated).day())
            switch s.kind {
            case .icy: out = "It thawed on \(ago) and froze again, with \(s.since < 0.005 ? "no new snow" : "only \(Show.fall(s.since)) of snow") since."
            case .wet: out = "Above freezing, so expect heavy, sticky snow, softest in the sun and lower down."
            default: out = "\(Show.fall(s.since)) has fallen since the thaw on \(ago), enough to cover most of the ice."
            }
        } else if s.kind == .wet { out = "Above freezing, so expect heavy, sticky snow." }
        else { out = s.fresh >= 0.05 ? "\(Show.fall(s.fresh)) of snow in the last two days, and it has stayed cold." : "It has stayed cold for weeks, so what’s there is packed but not icy." }
        if let wet = next.firstIndex(where: { $0.kind == .wet }), s.kind != .wet { out += wet == 0 ? " It warms up \(clock.name(ahead[0].day, midway: true)) and will soften." : " Milder weather later in the week will soften it." }
        else if s.kind == .wet, next.contains(where: { $0.kind == .icy || $0.kind == .firm }) { out += " Once it freezes again, expect ice." }
        else if let soft = next.max(by: { $0.fresh < $1.fresh }), soft.fresh - s.fresh > 0.05 { out += " More snow is on the way." }
        return out
    }
}

/// Thirty days of snowfall.
private struct Month: View {
    let days: [SnowDay]
    let clock: Clock

    var body: some View {
        if days.count > 7 {
            let last = days.lastIndex { ($0.total?.expected ?? 0) >= SnowAmount.countsAsSnow }, since = last.map { max(0, clock.ago(days[$0])) }
            let all = days.compactMap { $0.total?.expected }.reduce(0, +)
            Fold(title: "Snow", detail: since == nil ? "None in \(days.count) days" : since == 0 ? "It snowed today" : since == 1 ? "It snowed yesterday" : "Last snow \(since!) days ago") {
                Text(since.map { "\($0)" } ?? "–").font(.title3.weight(.heavy)).monospacedDigit().frame(width: 40, height: 40).background(Color.well, in: .circle)
            } inside: {
                VStack(alignment: .leading, spacing: 12) {
                    Canvas { context, size in
                        let most = max(0.05, days.compactMap { $0.total?.expected }.max() ?? 0), slot = size.width / CGFloat(days.count)
                        context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(.primary.opacity(0.18)))
                        for (i, d) in days.enumerated() {
                            guard let snow = d.total?.expected, snow >= 0.003 else { continue }
                            let tall = max(2, (size.height - 22) * snow / most), x = (CGFloat(i) + 0.5) * slot
                            context.fill(Path(CGRect(x: x - slot * 0.34, y: size.height - 1 - tall, width: slot * 0.68, height: tall)), with: .color(.accentColor))
                            // Small falls crowd each other's numbers out, so only the ones that matter get one.
                            if snow >= most * 0.3 { context.draw(Text("\(Int(Show.snowNumber(snow).rounded()))").font(.caption2.weight(.bold)).foregroundStyle(Color.primary), at: CGPoint(x: x, y: size.height - tall - 10)) }
                        }
                    }
                    .frame(height: 96).accessibilityHidden(true)
                    HStack { Text("\(days.count) days ago"); Spacer(); Text("Yesterday") }.font(.caption).foregroundStyle(.secondary)
                    Text("\(Show.fall(all)) in all, estimated by weather models.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: Sun and shade

/// How much of the trails has the sun at each hour today, and a way to see it on the mountain.
private struct SunCard: View {
    let mountain: Mountain
    let leave: () -> Void
    private struct Hour: Identifiable, Sendable { var id: Int; var time: Date; var share: Double }
    @State private var hours: [Hour] = []
    @State private var first: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "sun.max.fill").font(.headline).foregroundStyle(Color.caution).frame(width: 40, height: 40).background(Color.caution.opacity(0.14), in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sun and Shade").font(.headline.weight(.bold))
                    Text(first ?? "When the trails get the sun").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !hours.isEmpty {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(hours) { h in
                        VStack(spacing: 5) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4).fill(Color.well)
                                RoundedRectangle(cornerRadius: 4).fill(Color(0xEBA91C, 0xF2B632)).frame(height: max(h.share > 0.01 ? 3 : 0, 64 * h.share))
                            }
                            .frame(height: 64)
                            Text(LayerKey.clock(Double(h.id * 60)).filter { !$0.isWhitespace }.replacing(":00", with: "")).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .accessibilityElement().accessibilityLabel("\(LayerKey.clock(Double(h.id * 60))), \(Int(h.share * 100)) percent in the sun")
                    }
                }
                Text("How much of the marked trails the sun can reach today, hills in the way included, clouds not.").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Show on the Mountain", systemImage: "mountain.2.fill") { mountain.layer = .sunlight; leave() }.buttonStyle(WideStyle())
        }
        .cardBox()
        .task(id: mountain.resort) { await measure() }
    }

    private func measure() async {
        guard let map = mountain.map, let terrain = mountain.shape else { return }
        var calendar = Calendar.current
        calendar.timeZone = mountain.zone
        let day = Date.now, spots = map.trails.filter { !$0.isArea }.flatMap { t in t.path.enumerated().filter { $0.offset % 3 == 0 }.map(\.element) }
        let times = (8...16).compactMap { h in calendar.date(bySettingHour: h, minute: 0, second: 0, of: day).map { (h, $0) } }
        let made = await Task.detached(priority: .utility) { () -> [Hour] in
            let lit = terrain.sun(on: spots, at: times.map(\.1))
            return zip(times, lit).map { t, l in let known = l.compactMap { $0 }; return Hour(id: t.0, time: t.1, share: known.isEmpty ? 0 : Double(known.filter { $0 }.count) / Double(known.count)) }
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.smooth) { hours = made }
        if let best = made.max(by: { $0.share < $1.share }), best.share > 0 { first = "Sunniest around \(LayerKey.clock(Double(best.id * 60))), \(Int((best.share * 100).rounded()))% of the trails" }
    }
}

// MARK: A typical day

/// What your days here usually come to.
private struct TypicalDay: View {
    let days: [SkiDay]

    var body: some View {
        if !days.isEmpty {
            let n = Double(days.count), runs = Double(days.reduce(0) { $0 + $1.runs.count }) / n, down = days.reduce(0) { $0 + $1.vertical } / n
            Fold(title: days.count == 1 ? "Your Day Here" : "Your Typical Day Here", detail: "\(Show.runs(Int(runs.rounded()))), \(Show.height(down))") {
                Image(systemName: "figure.skiing.downhill").font(.headline).foregroundStyle(Color.riding).frame(width: 40, height: 40).background(Color.riding.opacity(0.13), in: .circle)
            } inside: {
                VStack(spacing: 16) {
                    TimeSplit(riding: days.reduce(0) { $0 + $1.skiingTime } / n, lifting: days.reduce(0) { $0 + $1.liftTime } / n, resting: days.reduce(0) { $0 + $1.restingTime } / n)
                    VStack(spacing: 0) {
                        line("First lift", clock { $0.legs.first?.segment.start ?? $0.start })
                        Divider()
                        line("Last run ends", clock { $0.legs.last?.segment.end ?? $0.end })
                        Divider()
                        line("Average speed on runs", Show.speed(days.reduce(0) { $0 + $1.distance } / max(1, days.reduce(0) { $0 + $1.skiingTime })))
                        Divider()
                        line("Longest wait between runs", Show.span(days.map { d in zip(d.legs, d.legs.dropFirst()).map { $1.segment.start - $0.segment.end }.max() ?? 0 }.max() ?? 0))
                    }
                }
            }
        }
    }

    private func line(_ name: String, _ value: String) -> some View { LabeledContent(name) { Text(value).font(.headline).monospacedDigit() }.frame(minHeight: 44) }

    /// The average time of day, by the clock where each day was skied.
    private func clock(_ of: (SkiDay) -> TimeInterval) -> String {
        let seconds = days.map { (of($0) + Double($0.secondsFromGMT)).truncatingRemainder(dividingBy: 86_400) }.reduce(0, +) / Double(days.count)
        return Show.time(seconds, .gmt)
    }
}

// MARK: Paper map

/// The resort's own map, from a photo or a file you add. It stays on this phone, so it opens without a signal.
struct PaperMap: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let place: ResortPlace
    @State private var document: PDFDocument?
    @State private var photo: PhotosPickerItem?
    @State private var picking = false
    @State private var browsing = false
    @State private var problem: String?

    private var file: URL { URL.documentsDirectory.appending(path: "Paper maps/\(place.name.replacing("/", with: "-")).pdf") }

    var body: some View {
        ZStack(alignment: .top) {
            if let document { MapPages(document: document).ignoresSafeArea() } else { empty }
            HStack {
                Button("Close", systemImage: "xmark") { dismiss() }.buttonStyle(RoundStyle())
                Spacer()
                if document != nil {
                    Menu("Change", systemImage: "ellipsis") {
                        Button("Use Another Photo", systemImage: "photo") { picking = true }
                        Button("Use Another File", systemImage: "folder") { browsing = true }
                        Button("Remove", systemImage: "trash", role: .destructive) { try? FileManager.default.removeItem(at: file); document = nil }
                    }
                    .buttonStyle(RoundStyle())
                }
            }
            .padding(16)
        }
        .background(Color.page.ignoresSafeArea())
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.pdf, .image]) { result in
            guard case .success(let from) = result else { return }
            let scoped = from.startAccessingSecurityScopedResource()
            defer { if scoped { from.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: from) { keep(data) } else { problem = "That file couldn’t be read." }
        }
        .onChange(of: photo) { Task { if let data = try? await photo?.loadTransferable(type: Data.self) { keep(data) } } }
        .alert("Couldn’t Add the Map", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
        .task { document = PDFDocument(url: file) }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "map").font(.system(size: 40, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text("Add the Paper Map").font(.title2.weight(.heavy))
            Text("Take a photo of the map at the lift, or save the resort’s own map from its web site. It opens here without a signal.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button("Choose a Photo", systemImage: "photo") { picking = true }.buttonStyle(WideStyle())
                Button("Choose a File", systemImage: "folder") { browsing = true }.buttonStyle(WideStyle())
                if let site = model.mountain.map?.areas.lazy.compactMap(\.website).first.flatMap({ URL(string: $0) }) { Link(destination: site) { Label("Open the Resort’s Site", systemImage: "safari") }.buttonStyle(WideStyle()) }
            }
            .padding(.top, 10)
            Spacer()
        }
        .padding(24).frame(maxWidth: 520)
    }

    /// Photos become a page too, so everything opens and zooms the same way.
    private func keep(_ data: Data) {
        let made: PDFDocument
        if let pdf = PDFDocument(data: data) { made = pdf }
        else if let image = UIImage(data: data), let page = PDFPage(image: image) { made = PDFDocument(); made.insert(page, at: 0) }
        else { problem = "That isn’t a picture or a PDF."; return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard made.write(to: file) else { problem = "There may not be enough space on this phone."; return }
        document = made
    }
}

private struct MapPages: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayDirection = .horizontal
        view.usePageViewController(document.pageCount > 1)
        view.backgroundColor = .clear
        view.document = document
        view.maxScaleFactor = 12
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) { if view.document != document { view.document = document; view.autoScales = true } }
}

// MARK: Offline

/// What's on the phone for a resort, and how much room all of them take.
private struct OfflineSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let place: ResortPlace
    let ready: Bool
    @State private var size: Int64 = 0
    @State private var clearing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Offline", detail: place.name, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
                VStack(spacing: 0) {
                    line("Trails and lifts", ready || model.mountain.map != nil && model.mountain.resort == place)
                    Divider()
                    line("The shape of the mountain", ready)
                    Divider()
                    line("Forest and lakes", ready)
                    Divider()
                    line("Snow forecast", model.conditions(place).forecast != nil, model.conditions(place).forecast.map { "from \($0.fetched.formatted(date: .omitted, time: .shortened))" })
                }
                .cardBox(14)
                Text(ready ? "Everything here works without a signal, and so does recording. The forecast is kept for a day." : model.mountain.loading ? "Being saved now. Stay on this page until it’s done." : "This resort couldn’t be saved. Check your connection.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
                if !ready, !model.mountain.loading { Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.mountain.retry(library: model.library) } }.buttonStyle(WideStyle()) }
                HStack { Text("All saved resorts"); Spacer(); Text(size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit() }.cardBox(14)
                Button("Remove Saved Resorts", systemImage: "trash") { clearing = true }.buttonStyle(WideStyle(tint: .riding))
                Text("Mont Tremblant comes with the app and always stays. Your days, routes and paper maps aren’t touched.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .padding(16).padding(.top, 2)
        }
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .alert("Remove saved resorts?", isPresented: $clearing) {
            Button("Remove", role: .destructive) { Task { await model.library.clear(); size = await Self.measure() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Each one is saved again the next time you open it with a signal.") }
        .task { size = await Self.measure() }
    }

    private func line(_ name: String, _ on: Bool, _ detail: String? = nil) -> some View {
        HStack {
            Text(name)
            Spacer()
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).accessibilityLabel("Saved") }
            else if model.mountain.loading { ProgressView() } else { Image(systemName: "circle.dashed").foregroundStyle(.tertiary).accessibilityLabel("Not saved") }
        }
        .frame(minHeight: 48).accessibilityElement(children: .combine)
    }

    private nonisolated static func measure() async -> Int64 {
        await Task.detached {
            ["Resorts", "Terrain", "Land"].reduce(Int64(0)) { sum, name in
                let folder = URL.applicationSupportDirectory.appending(path: name)
                let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
                return sum + (all?.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize } }.reduce(Int64(0)) { $0 + Int64($1) } ?? 0)
            }
        }.value
    }
}
