import Photos
import PhotosUI
import SkiCore
import SwiftUI

/// Fresh corduroy: the ridges a groomer leaves, running up the page.
struct Groomed: View {
    let base: Color
    let ridge: Color
    /// Slides the ridges sideways, for a little life behind a page.
    var slide: CGFloat = 0
    var gap: CGFloat = 15

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            // The passes bend together over a roll in the slope.
            func x(_ start: CGFloat, _ y: CGFloat) -> CGFloat {
                let t = y / max(1, size.height)
                return start + slide + sin(t * 2.6 + 0.5) * size.width * 0.16 - t * size.width * 0.22
            }
            var start = -size.width * 0.5
            while start < size.width * 1.6 {
                var p = Path()
                p.move(to: CGPoint(x: x(start, -10), y: -10))
                for y in stride(from: CGFloat(0), through: size.height + 12, by: 12) { p.addLine(to: CGPoint(x: x(start, y), y: y)) }
                context.stroke(p, with: .color(ridge), lineWidth: gap * 0.42)
                start += gap
            }
        }
        .accessibilityHidden(true)
    }
}

/// The season as a story: one thing to a page, each on fresh corduroy. Tap to move on, hold to stop and read.
struct YearStory: View {
    enum Page: Hashable { case opening, bests, vertical, busiest, longest, favorites, hours, friends, closing }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still
    @State var season: Int
    @State private var facts: Facts?
    @State private var index = 0
    @State private var gone = 0.0
    @State private var holding = false
    @State private var pressed: Date?
    @State private var picked: PhotosPickerItem?
    @State private var choosing = false
    @State private var photo: UIImage?
    @State private var note: String?

    private static let seconds = 6.5
    private var pages: [Page] {
        guard let f = facts else { return [.opening] }
        return [.opening, .bests, .vertical, .busiest, f.longest == nil ? nil : .longest, f.trail == nil && f.lift == nil ? nil : .favorites, .hours, f.friends.isEmpty ? nil : .friends, .closing].compactMap { $0 }
    }

    var body: some View {
        let page = pages[min(index, pages.count - 1)]
        ZStack {
            if let facts {
                StoryPage(page: page, facts: facts, photo: photo, moves: !still).id(page).transition(.opacity)
            } else { Groomed(base: Self.paint(.opening).0, ridge: Self.paint(.opening).1).ignoresSafeArea(); ProgressView().tint(.white) }
            Color.clear.contentShape(.rect).gesture(hold).accessibilityHidden(true)
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(pages.indices, id: \.self) { i in
                        GeometryReader { g in
                            Capsule().fill(.white.opacity(0.35))
                            Capsule().fill(.white).frame(width: g.size.width * (i < index ? 1 : i == index ? gone : 0))
                        }
                        .frame(height: 3)
                    }
                }
                HStack {
                    seasons
                    Spacer()
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).font(.headline).frame(width: 46, height: 46).background(.black.opacity(0.28), in: .circle).buttonStyle(Press())
                }
                Spacer()
                HStack(spacing: 10) {
                    Button("Save Picture", systemImage: "arrow.down.to.line") { Task { await save(page) } }.labelStyle(.iconOnly).frame(width: 50, height: 50).background(.black.opacity(0.28), in: .circle).buttonStyle(Press())
                    if let shared = shared(page) {
                        ShareLink(item: shared, preview: SharePreview("Season \(SeasonSummary.label(season))")) { Label("Share", systemImage: "square.and.arrow.up").padding(.horizontal, 22).frame(height: 50).background(.black.opacity(0.28), in: .capsule) }.buttonStyle(Press())
                    }
                    Spacer()
                    if page == .busiest {
                        Button { choosing = true } label: { Label(photo == nil ? "Add a Photo" : "Change", systemImage: "photo").lineLimit(1).fixedSize().padding(.horizontal, 18).frame(height: 50).background(.black.opacity(0.28), in: .capsule) }.buttonStyle(Press())
                    }
                }
                .disabled(facts == nil)
                if let note { Text(note).font(.footnote.weight(.semibold)).transition(.opacity) }
            }
            .font(.headline).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .statusBarHidden().environment(\.colorScheme, .light)
        .accessibilityAction(named: "Next") { move(1) }.accessibilityAction(named: "Back") { move(-1) }
        .sensoryFeedback(.selection, trigger: index)
        .task(id: season) { (facts, index, gone, photo) = (nil, 0, 0, nil); let found = await Facts.find(season, model); withAnimation { facts = found }; photo = await Self.photo(of: found.busiest) }
        .task(id: facts == nil) { await run() }
        // Out here, so it isn't taken away with the page it was opened from.
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .images)
        .onChange(of: picked) {
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self), let new = UIImage(data: data) { photo = new }
                self.picked = nil
            }
        }
    }

    private var seasons: some View {
        let all = Set(model.days.map(SeasonSummary.season)).sorted(by: >)
        return Menu {
            Picker("Season", selection: $season) { ForEach(all, id: \.self) { Text(SeasonSummary.label($0)).tag($0) } }
        } label: { HStack(spacing: 6) { Text("Corduroy").fontWeight(.heavy); Text(SeasonSummary.label(season)).opacity(0.75) }.font(.subheadline).frame(minHeight: 44) }
            .disabled(all.count < 2)
    }

    private var hold: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in if pressed == nil { pressed = .now; holding = true } }
            .onEnded { g in
                let short = pressed.map { Date.now.timeIntervalSince($0) < 0.3 } ?? false
                (pressed, holding) = (nil, false)
                if g.translation.height > 110 { dismiss() }
                else if abs(g.translation.width) > 50 { move(g.translation.width < 0 ? 1 : -1) }
                else if short { move(g.startLocation.x < 130 ? -1 : 1) }
            }
    }

    private func move(_ by: Int) {
        let next = index + by
        if next >= pages.count { if by > 0 { dismiss() }; return }
        withAnimation(.smooth(duration: 0.35)) { index = max(0, next) }
        gone = 0
    }

    private func run() async {
        guard facts != nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(33))
            // The last page stays until it's closed, and nobody is hurried along who asked for less motion.
            guard !holding, !choosing, picked == nil, !(still && gone >= 1) else { continue }
            gone = min(1, gone + 0.033 / Self.seconds)
            if gone >= 1, index < pages.count - 1, !still { move(1) }
        }
    }

    static func paint(_ page: Page) -> (Color, Color) {
        let (a, b): (UInt32, UInt32) = switch page {
        case .opening, .friends: (0x145CB3, 0x1150A0)
        case .bests, .longest: (0xC72C3B, 0xB32231)
        case .vertical, .hours: (0x16334F, 0x122B44)
        case .busiest: (0x0F6E6E, 0x0C6060)
        case .favorites: (0x7A3E12, 0x6B350E)
        case .closing: (0x145CB3, 0x1150A0)
        }
        return (Color(a, a), Color(b, b))
    }

    // MARK: Pictures

    private func shared(_ page: Page) -> SharedPicture? {
        guard let facts else { return nil }
        // Made only when it's really shared, so turning pages stays quick.
        return SharedPicture(name: "Season \(SeasonSummary.label(season).replacing("/", with: "-"))") { [photo] in Self.picture(page, facts, photo) }
    }

    @MainActor private static func picture(_ page: Page, _ facts: Facts, _ photo: UIImage?) -> Data {
        let r = ImageRenderer(content: StoryPage(page: page, facts: facts, photo: photo, moves: false).frame(width: 360, height: 640).dynamicTypeSize(.large).environment(\.colorScheme, .light))
        r.scale = 3
        return r.uiImage?.pngData() ?? Data()
    }

    private func save(_ page: Page) async {
        guard let facts else { return }
        holding = true
        defer { holding = false }
        let data = Self.picture(page, facts, photo)
        let words: String
        if await PHPhotoLibrary.requestAuthorization(for: .addOnly) != .authorized { words = "Allow Corduroy to add photos in Settings" }
        else {
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                words = "Saved to Photos"
            } catch { words = "Couldn’t be saved" }
        }
        withAnimation { note = words }
        Task { try? await Task.sleep(for: .seconds(2)); withAnimation { note = nil } }
    }

    /// A photo from the day itself, if photos were already allowed. Nobody gets asked in the middle of a story.
    private static func photo(of day: SkiDay?) async -> UIImage? {
        guard let day, [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) else { return nil }
        let how = PHFetchOptions()
        how.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", Date(timeIntervalSince1970: day.start) as NSDate, Date(timeIntervalSince1970: day.end) as NSDate)
        var best: PHAsset?
        PHAsset.fetchAssets(with: .image, options: how).enumerateObjects { a, _, _ in if !a.mediaSubtypes.contains(.photoScreenshot), best == nil || a.isFavorite { best = a } }
        guard let best else { return nil }
        let ask = PHImageRequestOptions()
        (ask.deliveryMode, ask.isNetworkAccessAllowed) = (.highQualityFormat, true)
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImage(for: best, targetSize: CGSize(width: 1200, height: 1200), contentMode: .aspectFill, options: ask) { image, _ in done.resume(returning: image) }
        }
    }
}

/// Everything the pages say, worked out once.
struct Facts {
    var season: Int
    var summary: SeasonSummary
    var days: [SkiDay]
    var highest: (height: Double, day: SkiDay)?
    var fastest: SkiDay?
    var longest: (day: SkiDay, leg: SkiDay.Leg)?
    var longestShape: DayShape?
    var busiest: SkiDay?
    var busiestShape: DayShape?
    /// Heights through the biggest day, evenly spaced.
    var hill: [Double] = []
    var trail: SeasonSummary.Tally?
    var lift: SeasonSummary.Tally?
    var friends: [(name: String, days: Int)] = []

    @MainActor static func find(_ season: Int, _ model: AppModel) async -> Facts {
        let days = model.days.filter { SeasonSummary.season(of: $0) == season }, s = SeasonSummary(days), store = model.store
        var f = Facts(season: season, summary: s, days: days)
        (f.fastest, f.longest, f.busiest) = (s.fastestDay, s.longestRun, s.biggestDay)
        (f.trail, f.lift) = (s.trails.first { $0.count > 1 }, s.lifts.first { $0.count > 1 })
        let busiest = s.biggestDay
        let (top, hill) = await Task.detached { () -> ((Double, SkiDay)?, [Double]) in
            var best: (Double, SkiDay)?
            for d in days { if let h = store.track(for: d).filter({ $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }).map(\.altitude).max(), h > best?.0 ?? -.infinity { best = (h, d) } }
            let track = busiest.map { store.track(for: $0).filter { $0.horizontalAccuracy <= 50 } } ?? []
            return (best, stride(from: 0, to: track.count, by: max(1, track.count / 160)).map { track[$0].altitude })
        }.value
        (f.highest, f.hill) = (top.map { (height: $0.0, day: $0.1) }, hill)
        if let d = f.longest?.day { f.longestShape = await DayShapes.shared.shape(for: d, store: store) }
        if let d = busiest { f.busiestShape = await DayShapes.shared.shape(for: d, store: store) }
        var with: [String: Int] = [:]
        for d in days { for name in Set(model.friends.alongside(d, place: store.place).map(\.name) + model.friends.tagged(d)) { with[name, default: 0] += 1 } }
        f.friends = with.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        return f
    }
}

private struct StoryPage: View {
    let page: YearStory.Page
    let facts: Facts
    let photo: UIImage?
    let moves: Bool
    @State private var on = false

    var body: some View {
        let (base, ridge) = YearStory.paint(page), s = facts.summary
        GeometryReader { box in
            ZStack {
                Groomed(base: base, ridge: ridge, gap: 22).scaleEffect(moves ? on ? 1.12 : 1 : 1.04, anchor: .bottom).animation(moves ? .linear(duration: 9) : nil, value: on)
                VStack(alignment: .leading, spacing: 18) {
                    if !moves { HStack(spacing: 6) { Text("Corduroy").fontWeight(.heavy); Text(SeasonSummary.label(facts.season)).opacity(0.75) }.font(.subheadline) }
                    Spacer(minLength: 0)
                    content(s, box.size)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.vertical, moves ? 118 : 30)
            }
            .foregroundStyle(.white)
        }
        .ignoresSafeArea()
        .onAppear { on = true }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func content(_ s: SeasonSummary, _ size: CGSize) -> some View {
        switch page {
        case .opening:
            line(0) { big("\(s.runs) \(s.runs == 1 ? "run" : "runs").") }
            line(1) { big("\(s.days) \(s.days == 1 ? "day" : "days").") }
            line(2) { big("One winter.") }
            line(3) { small("\(SeasonSummary.label(facts.season)) so far, \(s.resorts.map(\.name).formatted())") }
        case .bests:
            if let h = facts.highest { line(0) { fact("mountain.2.fill", "Highest point", Show.height(h.height), h.day) } }
            if let l = facts.longest { line(1) { fact("point.topleft.down.to.point.bottomright.curvepath", "Longest run", Show.distance(l.leg.segment.distance), l.day) } }
            if let f = facts.fastest { line(2) { fact("flame.fill", "Top speed", Show.speed(f.topSpeed), f) } }
        case .vertical:
            line(0) { small("All the way down, that’s") }
            line(1) { big(Show.height(s.vertical)) }
            if let words = Self.tall(s.vertical) { line(2) { Text(words).font(.title2.weight(.bold)) } }
            line(3) { Hill(heights: facts.hill).fill(.white.opacity(0.9)).frame(height: 130) }
        case .busiest:
            if let d = facts.busiest {
                line(0) { big("The day you kept going") }
                if let photo { line(1) { Image(uiImage: photo).resizable().scaledToFill().frame(height: size.height * 0.27).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 18)) } }
                else if let shape = facts.busiestShape { line(1) { DayDrawing(shape: shape, width: 2.4, tint: .white, lifts: .white.opacity(0.45)).frame(height: size.height * 0.24) } }
                line(2) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Show.runs(d.runs.count)), \(Show.height(d.vertical))").font(.title2.weight(.heavy))
                        Text("\(d.resort), \(Show.date(d))").font(.headline).opacity(0.8)
                        if let a = d.legs.first, let b = d.legs.last { Text("First chair \(Show.time(a.segment.start, d.timeZone)), done \(Show.time(b.segment.end, d.timeZone))").font(.headline).opacity(0.8) }
                    }
                }
            }
        case .longest:
            if let l = facts.longest {
                line(0) { small("You never wanted this one to end") }
                line(1) { big(l.leg.title) }
                if let shape = facts.longestShape { line(2) { DayDrawing(shape: DayShape.only(l.leg.id, of: shape), width: 5, tint: .white, lifts: .clear).frame(height: size.height * 0.28) } }
                line(3) { Text("\(Show.distance(l.leg.segment.distance)) and \(Show.height(l.leg.segment.vertical)) down in \(Show.lap(l.leg.segment.duration))").font(.title3.weight(.bold)) }
            }
        case .favorites:
            line(0) { big("You kept coming back") }
            if let t = facts.trail { line(1) { favorite("Skied \(t.count) times", TrailSign(name: t.name, difficulty: .some(t.difficulty))) } }
            if let l = facts.lift { line(2) { favorite("Ridden \(l.count) times", TrailSign(name: l.name)) } }
        case .hours:
            line(0) { big("Where the time went") }
            let all = max(1, s.skiingTime + s.liftTime + s.restingTime)
            ForEach(Array([("Riding", s.skiingTime, Color(0xFF6B74, 0xFF6B74)), ("On lifts", s.liftTime, .white), ("Standing around", s.restingTime, .white.opacity(0.45))].enumerated()), id: \.offset) { i, part in
                line(Double(i) + 1) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) { Text(part.0).font(.headline); Spacer(); Amount(text: Show.span(part.1), style: .title2) }
                        GeometryReader { g in Capsule().fill(part.2).frame(width: max(6, g.size.width * (on || !moves ? part.1 / all : 0))).animation(.smooth(duration: 1.1).delay(0.4 + Double(i) * 0.15), value: on) }.frame(height: 12)
                    }
                }
            }
            if s.skiingTime > 60, s.liftTime > 60 { line(4) { small("\(Show.lap(s.liftTime / s.skiingTime * 60)) on a lift for every minute of riding") } }
        case .friends:
            line(0) { big("Better together") }
            ForEach(Array(facts.friends.prefix(4).enumerated()), id: \.offset) { i, f in
                line(Double(i) + 1) { HStack(spacing: 14) { Text(f.name).font(.title2.weight(.heavy)); Spacer(); Text("\(f.days) \(f.days == 1 ? "day" : "days")").font(.headline).opacity(0.8) } }
            }
        case .closing:
            line(0) { big("See you up there") }
            line(1) { RunField(days: facts.days, color: .white).frame(height: 70) }
            line(2) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 16) {
                    ForEach(s.strip + [Stat(value: Show.speed(s.topSpeed), name: "top speed", symbol: ""), Stat(value: Show.span(s.skiingTime), name: "riding", symbol: "")]) { x in
                        VStack(alignment: .leading, spacing: 0) { Amount(text: x.value, style: .title); Text(x.name).font(.subheadline.weight(.semibold)).opacity(0.75) }
                    }
                }
            }
        }
    }

    private func line(_ i: Double, @ViewBuilder _ inside: () -> some View) -> some View {
        inside().opacity(on || !moves ? 1 : 0).offset(y: on || !moves ? 0 : 26).animation(moves ? .smooth(duration: 0.6).delay(0.12 + i * 0.16) : nil, value: on)
    }
    private func big(_ s: String) -> some View { Text(s).font(.system(size: 50, weight: .black)).fontWidth(.condensed).minimumScaleFactor(0.6).lineSpacing(-6).fixedSize(horizontal: false, vertical: true) }
    private func small(_ s: String) -> some View { Text(s).font(.title3.weight(.semibold)).opacity(0.85).fixedSize(horizontal: false, vertical: true) }

    private func fact(_ symbol: String, _ name: String, _ value: String, _ day: SkiDay) -> some View {
        HStack(spacing: 18) {
            Image(systemName: symbol).font(.title.weight(.bold)).foregroundStyle(YearStory.paint(page).0).frame(width: 68, height: 68).background(.white, in: .rect(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.headline)
                Text(value).font(.system(size: 38, weight: .black)).fontWidth(.condensed)
                Text("\(day.resort), \(Show.shortDate(day))").font(.subheadline.weight(.medium)).opacity(0.8).lineLimit(1)
            }
        }
        .padding(.vertical, 8)
    }

    private func favorite(_ words: String, _ sign: TrailSign) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(words).font(.title3.weight(.bold)); sign.scaleEffect(1.2, anchor: .leading) }.padding(.vertical, 6)
    }

    /// A height as something people have stood under.
    static func tall(_ meters: Double) -> String? {
        let things = [("Eiffel Towers", 330.0), ("CN Towers", 553.3), ("Mount Everests", 8849.0)]
        guard let t = things.last(where: { meters / $0.1 >= 2 }) else { return nil }
        let n = meters / t.1
        return "\(n < 10 ? n.formatted(.number.precision(.fractionLength(0...1))) : Int(n.rounded()).formatted()) \(t.0), top to bottom"
    }
}

extension DayShape {
    /// One run by itself.
    static func only(_ id: Int, of all: DayShape) -> DayShape {
        var one = all
        (one.runs, one.lifts) = (all.runs.filter { $0.id == id }, [])
        return one
    }
}

/// A day's heights as a mountain range.
private struct Hill: Shape {
    let heights: [Double]
    func path(in r: CGRect) -> Path {
        guard let low = heights.min(), let high = heights.max(), high > low, heights.count > 1 else { return Path() }
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        for (i, h) in heights.enumerated() { p.addLine(to: CGPoint(x: r.minX + r.width * CGFloat(i) / CGFloat(heights.count - 1), y: r.maxY - 4 - (r.height - 4) * (h - low) / (high - low))) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
        return p
    }
}
