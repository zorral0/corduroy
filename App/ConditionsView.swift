import CoreLocation
import SkiCore
import SwiftUI

/// Snow forecast and avalanche danger for one resort.
@MainActor @Observable final class Conditions {
    private(set) var resort: ResortPlace?
    /// Such as "Québec, Canada".
    private(set) var region: String?
    private(set) var trails: Int?
    private(set) var lifts: Int?
    private(set) var forecast: Fetched<SnowForecast>?
    /// Hour by hour, for the weather boxes. The page still works without it.
    private(set) var hours: WeatherHours?
    private(set) var avalanche: Fetched<AvalancheZone>?
    /// Set once every feed has been asked, so "nobody covers this" is only said when it's true.
    private(set) var avalancheChecked = false
    private(set) var loading = false
    private(set) var failed = false

    /// How the snow probably feels, day by day, for as far back and ahead as the forecast goes.
    func surfaces(top: Bool) -> [(day: SnowDay, surface: SnowSurface)] {
        guard let days = (top ? forecast?.value.summit : forecast?.value.base)?.days else { return [] }
        return Array(zip(days, SnowSurface.over(days)))
    }

    func load(_ place: ResortPlace, library: ResortLibrary) async {
        if place == resort {
            // Asked for again while it's on its way, or already here and fresh. Without the trail map the heights are a guess, so try again.
            if loading { return }
            if let forecast, forecast.age() < 3600, trails != nil { return }
        }
        if place != resort { (forecast, hours, avalanche, region, trails, lifts, avalancheChecked) = (nil, nil, nil, nil, nil, nil, false) }
        (resort, loading, failed) = (place, true, false)
        defer { if resort == place { loading = false } }
        let c = place.place
        async let danger = AvalancheClient().zone(at: c)
        async let where_ = Self.region(c)
        let map = await library.map(near: c)
        let heights = await Self.heights(place, lifts: map?.lifts ?? [])
        guard resort == place else { return }
        if let map { (trails, lifts) = (Set(map.trails.compactMap(\.name)).count, map.lifts.count) }
        async let byHour = WeatherHours.fetch(c, base: heights.base, top: heights.top)
        let snow = try? await SnowForecastClient().forecast(latitude: c.latitude, longitude: c.longitude,
                                                            baseElevation: heights.base, summitElevation: heights.top)
        guard resort == place else { return }
        forecast = snow ?? forecast
        failed = snow == nil
        let (found, name) = await (byHour, where_)
        guard resort == place else { return }
        hours = found ?? hours
        region = name ?? region
        do { avalanche = try await danger; avalancheChecked = true } catch { avalancheChecked = false }
    }

    /// Only a rounded place is asked about, since it can come from someone's own track.
    private static func region(_ c: Coordinate) async -> String? {
        let rough = CLLocation(latitude: (c.latitude * 100).rounded() / 100, longitude: (c.longitude * 100).rounded() / 100)
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(rough).first else { return nil }
        return [p.administrativeArea, p.country].compactMap { $0 }.joined(separator: ", ")
    }

    /// The lowest and highest lift stations, which is where people actually ski.
    private static func heights(_ place: ResortPlace, lifts: [SkiLift]) async -> (base: Double, top: Double) {
        let around = GeoBox(south: place.place.latitude, west: place.place.longitude, north: place.place.latitude, east: place.place.longitude).grown(by: 6000)
        let loader = TerrainLoader(cache: .applicationSupportDirectory.appending(path: "Terrain"))
        guard let grid = try? await loader.grid(for: around, resolution: 60) else { return (500, 1000) }
        let all = lifts.flatMap { [$0.path.first!, $0.path.last!] }.compactMap { grid.height(latitude: $0.latitude, longitude: $0.longitude) }
        guard let low = all.min(), let high = all.max() else {
            let h = grid.height(latitude: place.place.latitude, longitude: place.place.longitude) ?? 1000
            return (h, h)
        }
        return (low, high)
    }
}

/// Snow, sky, temperature and wind for every hour, at the bottom and the top of the lifts.
struct WeatherHours: Sendable {
    struct Hour: Sendable {
        var time: Date
        /// Meters that fell in the hour ending now.
        var snow: Double
        /// The World Meteorological Organization's number for the sky.
        var sky: Int
        var temperature: Double
        var gust: Double
    }

    var base: [Hour]
    var top: [Hour]

    private struct Answer: Decodable {
        struct Hourly: Decodable {
            var time: [Double]
            var snowfall, weather_code, temperature_2m, wind_gusts_10m: [Double?]
        }
        var hourly: Hourly
    }

    static func fetch(_ c: Coordinate, base: Double, top: Double) async -> WeatherHours? {
        let lat = String(format: "%.2f", c.latitude), lon = String(format: "%.2f", c.longitude)
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            .init(name: "latitude", value: "\(lat),\(lat)"), .init(name: "longitude", value: "\(lon),\(lon)"),
            .init(name: "elevation", value: "\(Int(base.rounded())),\(Int(top.rounded()))"),
            .init(name: "past_days", value: "1"), .init(name: "forecast_days", value: "11"),
            .init(name: "timeformat", value: "unixtime"), .init(name: "timezone", value: "auto"), .init(name: "wind_speed_unit", value: "ms"),
            .init(name: "hourly", value: "snowfall,weather_code,temperature_2m,wind_gusts_10m"),
        ]
        // The last answer is kept, so a lift ride without signal still shows something.
        let folder = URL.cachesDirectory.appending(path: "Feeds"), kept = folder.appending(path: "hours-1_\(lat)_\(lon)_\(Int(base))_\(Int(top)).json")
        var data: Data?
        if let (fresh, status) = try? await Feed.load(parts.url!), status == 200 {
            data = fresh
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? fresh.write(to: kept, options: .atomic)
        }
        guard let data = data ?? (try? Data(contentsOf: kept)), let both = try? JSONDecoder().decode([Answer].self, from: data), both.count == 2 else { return nil }
        let lists = both.map { a in
            let h = a.hourly
            return h.time.indices.compactMap { i -> Hour? in
                guard i < h.snowfall.count, let snow = h.snowfall[i], let sky = h.weather_code[i], let t = h.temperature_2m[i], let g = h.wind_gusts_10m[i] else { return nil }
                return Hour(time: Date(timeIntervalSince1970: h.time[i]), snow: snow / 100, sky: Int(sky), temperature: t, gust: g)
            }
        }
        return WeatherHours(base: lists[0], top: lists[1])
    }

    /// One picture for a stretch of hours. Snow or rain for a couple of them matters more than the cloud in between.
    static func symbol(_ hours: [Hour], night: Bool) -> String {
        let wet = hours.filter { $0.sky >= 51 }
        let counted = Dictionary(grouping: wet.count >= 2 ? wet : hours, by: { picture($0.sky, night) })
        return counted.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key ?? "cloud.fill"
    }

    private static func picture(_ sky: Int, _ night: Bool) -> String {
        switch sky {
        case 0: night ? "moon.stars.fill" : "sun.max.fill"
        case 1, 2: night ? "cloud.moon.fill" : "cloud.sun.fill"
        case 45, 48: "cloud.fog.fill"
        case 56, 57, 66, 67: "cloud.sleet.fill"
        case 51...55: "cloud.drizzle.fill"
        case 61...65, 80...82: "cloud.rain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 95...: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }
}

/// What the avalanche center says about where you are.
struct DangerCard: View {
    let conditions: Conditions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Avalanche Danger").font(.headline.weight(.bold))
            if let z = conditions.avalanche?.value {
                HStack(spacing: 12) {
                    if let r = z.rating() {
                        Text("\(r.rawValue)").font(.title3.bold()).foregroundStyle(r.ink).frame(width: 44, height: 44).background(r.color, in: .rect(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(z.rating()?.words ?? (z.isExpired() ? "This forecast has expired" : "No rating right now")).font(.headline)
                        Text(z.name).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let bands = z.today()?.bands, bands.count > 1 {
                    ForEach(bands, id: \.name) { b in LabeledContent(b.name, value: b.rating?.words ?? b.stated).font(.subheadline) }
                }
                if !z.problems.isEmpty { Text(z.problems.map(\.name).joined(separator: ", ")).font(.subheadline) }
                if let warning = z.warning { Text(warning).font(.subheadline.weight(.medium)) }
                if let link = z.link ?? z.centerLink { Link("Read the full forecast from \(z.center)", destination: link).font(.subheadline) }
            } else if conditions.avalancheChecked {
                Text("No avalanche center we can read covers this area. That doesn’t mean there’s no danger off the marked trails.").font(.subheadline).foregroundStyle(.secondary)
            } else if conditions.loading {
                ProgressView()
            } else {
                Text("Couldn’t be checked. Look it up before leaving the marked trails.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .cardBox()
    }
}

/// Dates and hours in the resort's own time.
struct Clock {
    var zone: TimeZone
    init(_ name: String) { zone = TimeZone(identifier: name) ?? .current }

    func text(_ d: Date, _ style: Date.FormatStyle) -> String {
        var style = style
        style.timeZone = zone
        return d.formatted(style)
    }

    func name(_ d: SnowDay, midway: Bool = false) -> String {
        var calendar = Calendar.current
        calendar.timeZone = zone
        if calendar.isDateInToday(d.liftsOpen) { return midway ? "today" : "Today" }
        if calendar.isDateInTomorrow(d.liftsOpen) { return midway ? "tomorrow" : "Tomorrow" }
        return text(d.liftsOpen, .dateTime.weekday(.wide))
    }

    /// How many days before today it was.
    func ago(_ d: SnowDay) -> Int {
        var calendar = Calendar.current
        calendar.timeZone = zone
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: d.liftsOpen), to: calendar.startOfDay(for: .now)).day ?? 0
    }

    /// "9–11a", "4p–9a", or "09–11" on a 24-hour clock.
    func span(_ from: Date, _ to: Date) -> String {
        let style = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .narrow))
        let a = text(from, style).filter { !$0.isWhitespace }, b = text(to, style).filter { !$0.isWhitespace }
        let same = a.last?.isLetter == true && a.last == b.last
        return "\(same ? a.dropLast() : a[...])–\(b)"
    }
}

/// The next few days, one page each: how much falls and when, and what it's like out.
struct NextDays: View {
    let days: [SnowDay]
    let hours: [WeatherHours.Hour]
    let clock: Clock
    @Environment(\.dynamicTypeSize) private var size

    private struct Part: Identifiable { var id: Int; var from: Date; var to: Date; var hours: [WeatherHours.Hour] }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 28) {
                ForEach(days) { d in
                    page(d).containerRelativeFrame(.horizontal) { width, _ in width - 56 }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollIndicators(.hidden)
        .padding(.vertical, 16)
        .background(Color.card)
        .clipShape(.rect(cornerRadius: 22))
    }

    private func page(_ d: SnowDay) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(clock.name(d)).font(.title3.bold())
                    Spacer()
                    ForEach(d.callouts, id: \.self) { Image(systemName: $0.symbol).foregroundStyle(Color.caution).accessibilityLabel($0.words) }
                }
                let night = clock.name(d) == "Today" ? "Last night" : "Overnight", all = Show.range(d.total).map { "Likely \($0)" } ?? "In all"
                if size.isAccessibilitySize {
                    amount(d.total?.expected, all)
                    amount(d.overnight?.expected, night)
                    amount(daytime(d), "Daytime")
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        amount(d.overnight?.expected, night)
                        Text("+").foregroundStyle(.secondary)
                        amount(daytime(d), "Daytime")
                        Text("=").foregroundStyle(.secondary)
                        amount(d.total?.expected, all)
                    }
                }
            }
            if !hours.isEmpty {
                let parts = parts(d)
                // Four boxes side by side don't fit the biggest text, so they stack and the chart goes.
                if size.isAccessibilitySize {
                    VStack(spacing: 8) { ForEach(parts) { weather($0) } }
                } else {
                    VStack(spacing: 8) {
                        bars(parts).frame(height: 64)
                        HStack(spacing: 8) { ForEach(parts) { weather($0) } }
                    }
                }
            }
        }
    }

    /// Rounded so that whole centimeters add up on screen: 1.4 + 2.2 = 3.6 reads "1 + 3 = 4", not "1 + 2 = 4".
    private func daytime(_ d: SnowDay) -> Double? {
        guard Show.metric, let night = d.overnight?.expected, let day = d.whileLiftsRun?.expected, let all = d.total?.expected, night >= 0.005, day >= 0.005 else { return d.whileLiftsRun?.expected }
        return max(0.01, (all * 100).rounded() / 100 - (night * 100).rounded() / 100)
    }

    private func amount(_ snow: Double?, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Amount(text: snow.map(Show.fall) ?? "–")
            Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    /// The night, then three stretches of the ski day.
    private func parts(_ d: SnowDay) -> [Part] {
        let open = d.liftsOpen, day = d.end.timeIntervalSince(open)
        let cuts = [d.start, open, open + (day * 0.3 / 3600).rounded() * 3600, open + (day * 0.7 / 3600).rounded() * 3600, d.end]
        return zip(cuts, cuts.dropFirst()).enumerated().map { i, c in Part(id: i, from: c.0, to: c.1, hours: hours.filter { $0.time > c.0 && $0.time <= c.1 }) }
    }

    private func bars(_ parts: [Part]) -> some View {
        // A centimeter an hour is steady snow, so a light dusting never fills the chart.
        let most = max(0.01, parts.flatMap(\.hours).map(\.snow).max() ?? 0)
        return Canvas { context, size in
            for y in [0, 0.5, 1] { context.fill(Path(CGRect(x: 0, y: (size.height - 1) * y, width: size.width, height: 1)), with: .color(.primary.opacity(0.1))) }
            let width = (size.width - 24) / 4
            for p in parts where !p.hours.isEmpty {
                let slot = width / CGFloat(p.hours.count)
                for (i, h) in p.hours.enumerated() where h.snow > 0 {
                    let tall = max(1.5, (size.height - 2) * h.snow / most)
                    context.fill(Path(CGRect(x: CGFloat(p.id) * (width + 8) + CGFloat(i) * slot, y: size.height - tall, width: max(1, slot - 1), height: tall)), with: .color(.accentColor))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func weather(_ p: Part) -> some View {
        // The night's low, then how warm it is on average while the lifts run.
        let all = p.hours.map(\.temperature), warmth = p.id == 0 ? all.min() : all.isEmpty ? nil : all.reduce(0, +) / Double(all.count), gust = p.hours.map(\.gust).max()
        return VStack(spacing: 8) {
            Text(clock.span(p.from, p.to)).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: WeatherHours.symbol(p.hours, night: p.id == 0)).font(.title3).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary).frame(height: 26)
            if let warmth { Text(p.id == 0 ? "Low \(Show.degrees(warmth))" : Show.degrees(warmth)).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7) }
            if let gust {
                HStack(spacing: 3) { Image(systemName: "wind").imageScale(.small); Text(Show.speed(gust)) }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .monospacedDigit()
        .padding(.vertical, 10).padding(.horizontal, 5)
        .frame(maxWidth: .infinity)
        .background(Color.well, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// Ten days side by side: the bar is the forecast, the box behind it is where it's likely to land.
struct Outlook: View {
    let days: [SnowDay]
    let past: [SnowDay]
    let hours: [WeatherHours.Hour]
    let clock: Clock
    @ScaledMetric(relativeTo: .subheadline) private var column = 78.0
    private let tall = 92.0

    var body: some View {
        let most = max(0.1, days.compactMap { $0.total.map { max($0.expected, $0.high ?? 0) } }.max() ?? 0)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Outlook").font(.title3.bold())
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { key }
                    VStack(alignment: .leading, spacing: 4) { key }
                }
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) { ForEach(days) { day($0, most) } }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollIndicators(.hidden)
            let fallen = past.compactMap { $0.total?.expected }.reduce(0, +)
            if !past.isEmpty {
                Divider().padding(.horizontal, 16)
                VStack(alignment: .leading, spacing: 1) {
                    Amount(text: Show.fall(fallen))
                    Text("Last 7 days, estimated by weather models").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: .rect(cornerRadius: 22))
        .clipShape(.rect(cornerRadius: 22))
    }

    @ViewBuilder private var key: some View {
        swatch("Overnight") { Rectangle().fill(Color.accentColor) }
        swatch("Daytime") { Rectangle().fill(Color.accentColor.opacity(0.45)) }
        swatch("Likely range") { rangeBox }
    }

    private func swatch(_ name: String, @ViewBuilder _ mark: () -> some View) -> some View {
        HStack(spacing: 6) {
            mark().frame(width: 14, height: 14)
            Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var rangeBox: some View {
        Rectangle().fill(Color.primary.opacity(0.07))
            .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.3)).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.3)).frame(height: 1) }
    }

    private func day(_ d: SnowDay, _ most: Double) -> some View {
        let night = (d.overnight?.expected ?? 0) / most * tall, open = (d.whileLiftsRun?.expected ?? 0) / most * tall
        let light = hours.filter { $0.time > d.liftsOpen && $0.time <= d.end }
        return VStack(spacing: 8) {
            VStack(spacing: 0) {
                Amount(text: d.total.map { Show.fall($0.expected) } ?? "–", style: .headline)
                Text(Show.range(d.total) ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) { ForEach(0..<4, id: \.self) { _ in Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1); Spacer(minLength: 0) } }.padding(.horizontal, -4)
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.horizontal, -4)
                if let low = d.total?.low, let high = d.total?.high, high >= 0.005 {
                    rangeBox.frame(width: 44, height: max(2, (high - low) / most * tall)).offset(y: -low / most * tall)
                }
                VStack(spacing: 0) {
                    Rectangle().fill(Color.accentColor.opacity(0.45)).background(Color.card).frame(height: open)
                    Rectangle().fill(Color.accentColor).frame(height: night)
                }
                .frame(width: 18)
            }
            .frame(height: tall, alignment: .bottom)
            VStack(spacing: 7) {
                Text(clock.text(d.liftsOpen, .dateTime.weekday(.abbreviated).day())).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                if !light.isEmpty {
                    Image(systemName: WeatherHours.symbol(light, night: false)).font(.title3).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary).frame(height: 26)
                }
                if let c = d.coldest, let w = d.warmest { Text("\(Show.degrees(c).dropLast()) to \(Show.degrees(w))").font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7) }
                if let g = d.gust {
                    HStack(spacing: 3) { Image(systemName: "wind").imageScale(.small); Text(Show.speed(g)) }
                        .font(.caption).foregroundStyle(d.callouts.contains(.strongGusts) ? AnyShapeStyle(Color.riding) : AnyShapeStyle(.secondary)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(Color.well, in: .rect(cornerRadius: 12))
        }
        .monospacedDigit()
        .frame(width: column)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(clock.name(d))
        .accessibilityValue([d.total.map { "\(Show.fall($0.expected)) of snow" }, d.coldest.flatMap { c in d.warmest.map { "\(Show.degrees(c)) to \(Show.degrees($0))" } },
                             d.gust.map { "gusts \(Show.speed($0))" }].compactMap { $0 }.joined(separator: ", "))
    }
}

extension SnowDay.Callout {
    var words: String {
        switch self {
        case .overnightFreeze: "Freezes hard overnight, so expect a firm morning."
        case .daytimeThaw: "Warms above freezing, so expect soft or sticky snow."
        case .strongGusts: "Windy enough that lifts may slow or stop."
        }
    }
}

extension AvalancheRating {
    var words: String {
        switch self {
        case .low: "Low"
        case .moderate: "Moderate"
        case .considerable: "Considerable"
        case .high: "High"
        case .extreme: "Extreme"
        }
    }
    /// The international danger scale's own colors, which people already know.
    var color: Color {
        switch self {
        case .low: Color(0x50B848, 0x50B848)
        case .moderate: Color(0xFFF200, 0xFFF200)
        case .considerable: Color(0xF7941E, 0xF7941E)
        case .high: Color(0xED1C24, 0xED1C24)
        case .extreme: Color(0x231F20, 0x000000)
        }
    }
    var ink: Color { self == .high || self == .extreme ? .white : .black }
}

extension Show {
    /// Centimeters or inches, for charts.
    static func snowNumber(_ meters: Double) -> Double { metric ? meters * 100 : meters * 39.3701 }
    static func snow(_ meters: Double) -> String {
        let n = snowNumber(meters)
        return (metric ? "\(Int(n.rounded()))" : n.formatted(.number.precision(.fractionLength(n < 3 ? 1 : 0)))) + (metric ? " cm" : " in")
    }
    /// Snowfall, where a dusting isn't nothing.
    static func fall(_ meters: Double) -> String {
        let n = snowNumber(meters)
        if n >= 0.05, n < (metric ? 0.5 : 0.1) { return metric ? "<1 cm" : "<0.1 in" }
        return n < 0.05 ? (metric ? "0 cm" : "0 in") : snow(meters)
    }
    /// "2–6 cm", or nil when the forecast gave no range.
    static func range(_ s: SnowAmount?) -> String? {
        guard let low = s?.low, let high = s?.high else { return nil }
        let (a, b) = (Int(snowNumber(low).rounded(.down)), Int(snowNumber(high).rounded(.up)))
        return b == 0 ? nil : "\(a)–\(b) \(metric ? "cm" : "in")"
    }
    static func degrees(_ celsius: Double) -> String { "\(Int((metric ? celsius : celsius * 1.8 + 32).rounded()))°".replacing("-", with: "−") }
}
