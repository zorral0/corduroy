import SkiCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = AppModel.myName
    @State private var health = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // The empty box is as wide as the close button, so the title sits in the middle.
                SheetHeader(title: "Settings", close: { dismiss() }) { Color.clear.frame(width: 46, height: 46).accessibilityHidden(true) }
                HStack(spacing: 14) {
                    Avatar(name: name, side: 52, mine: true)
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Your name", text: $name).font(.headline).textContentType(.name).submitLabel(.done)
                        Text("Friends see it when you send them a day").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .cardBox()
                .onChange(of: name) { AppModel.myName = name.trimmingCharacters(in: .whitespaces) }
                Button { health = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "heart.fill").font(.title3).foregroundStyle(Color.riding).frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Heart and Health").font(.headline).foregroundStyle(Color.primary)
                            Text(Pulse.shared.strap.chosen?.name ?? (Health.shared.isOn ? "Saving days to Apple Health" : "Heart rate, workouts and energy")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .cardBox().contentShape(.rect)
                }
                .buttonStyle(Press()).sheet(isPresented: $health) { HealthPage() }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your data").font(.headline).accessibilityAddTraits(.isHeader)
                    Text("Days, tracks and saved places stay on this iPhone. There’s no account. To show a resort, the app asks map and weather services about the area, and never sends your track.")
                        .font(.subheadline)
                }
                .cardBox()
                VStack(alignment: .leading, spacing: 0) {
                    Text("Where it comes from").font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 6)
                    credit("Trails and lifts", "© OpenStreetMap contributors", "https://www.openstreetmap.org/copyright")
                    credit("Mountain heights", "© Mapterhorn", "https://mapterhorn.com/attribution")
                    credit("Forests and lakes", "© ESA WorldCover", "https://esa-worldcover.org/")
                    credit("Weather", SnowForecast.credit, "https://open-meteo.com/")
                    credit("Open trails, Europe", "LiftRadar, CC BY 4.0", "https://liftradar.eu/")
                    credit("Open trails, Norway", "Fnugg", "https://fnugg.no/")
                    credit("Open trails, France", "open-piste, CC BY 4.0", "https://open-piste.raed.dev/")
                    credit("Avalanche danger, US", "Avalanche.org and its centers", "https://avalanche.org/")
                    credit("Avalanche danger, Canada", "Avalanche Canada", "https://avalanche.ca/")
                    credit("Avalanche danger, Europe", "European Avalanche Warning Services", "https://www.avalanches.org/", last: true)
                }
                .cardBox()
                Text("Corduroy is a personal project. It isn’t made by or connected with Slopes.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
            }
            .page().padding(.top, 8)
        }
        .background(Color.page)
    }

    @ViewBuilder private func credit(_ what: String, _ who: String, _ link: String, last: Bool = false) -> some View {
        Link(destination: URL(string: link)!) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(what).foregroundStyle(Color.primary)
                    Text(who).font(.subheadline).foregroundStyle(Color.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.subheadline.weight(.semibold))
            }
            .padding(.vertical, 10).contentShape(.rect)
        }
        if !last { Divider() }
    }
}

/// Which of the resort's trails you've skied, and which are left, as the signs you'd look for.
struct TrailChecklist: View {
    private struct Sign: Identifiable { var name: String; var difficulty: Difficulty?; var id: String { name } }
    private struct Level: Identifiable { var name: String; var signs: [Sign]; var id: String { name } }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let resort: ResortPlace
    let skied: Set<String>
    @State private var trails: [Sign]?
    @State private var showsSkied = false

    var body: some View {
        ScrollView {
            if let trails {
                let done = trails.filter { skied.contains($0.name) }.count
                VStack(alignment: .leading, spacing: 14) {
                    StatStrip(stats: [Stat(value: "\(done)", name: "skied", symbol: "checkmark"),
                                      Stat(value: "\(trails.count - done)", name: "left", symbol: "flag.fill"),
                                      Stat(value: trails.isEmpty ? "–" : (Double(done) / Double(trails.count)).formatted(.percent.precision(.fractionLength(0))), name: "of the trails", symbol: "percent")])
                        .padding(.vertical, 4)
                    Picker("Show", selection: $showsSkied) { Text("Left to ski").tag(false); Text("Skied").tag(true) }.pickerStyle(.segmented)
                    let levels = levels(trails.filter { skied.contains($0.name) == showsSkied })
                    if levels.isEmpty {
                        Text(trails.isEmpty ? "This resort has no named trails on OpenStreetMap yet." : showsSkied ? "None yet. They move over here as you ski them." : "You’ve skied every named trail here.")
                            .cardBox()
                    }
                    ForEach(levels) { level in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(level.name).font(.headline).accessibilityAddTraits(.isHeader)
                                Spacer()
                                Text("\(level.signs.count)").font(.headline).monospacedDigit().foregroundStyle(.secondary)
                            }
                            Flow(spacing: 8) {
                                ForEach(level.signs) { s in
                                    Button { open(s) } label: { TrailSign(name: s.name, difficulty: .some(s.difficulty)).frame(minHeight: 44) }.buttonStyle(CardButton())
                                }
                            }
                        }
                        .cardBox()
                    }
                }
                .page()
            } else { ProgressView().padding(.top, 120).frame(maxWidth: .infinity) }
        }
        .background(Color.page)
        .navigationTitle(resort.name).navigationBarTitleDisplayMode(.inline)
        .task {
            let map = await model.library.map(near: resort.place)
            trails = Dictionary(grouping: (map?.trails ?? []).filter { $0.name != nil }, by: { $0.name! })
                .map { Sign(name: $0.key, difficulty: $0.value.lazy.compactMap(\.difficulty).first) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func levels(_ signs: [Sign]) -> [Level] {
        let order: [Difficulty?] = [.novice, .easy, .intermediate, .advanced, .expert, .freeride, nil]
        return order.compactMap { d in
            let some = signs.filter { $0.difficulty == d }
            return some.isEmpty ? nil : Level(name: d.label, signs: some)
        }
    }

    private func open(_ s: Sign) {
        Task {
            await model.mountain.open(resort, library: model.library)
            model.mountain.pick = .trail(s.name)
            if let path = model.mountain.map?.trails.first(where: { $0.name == s.name })?.path { model.mountain.focus = path[path.count / 2] }
            dismiss()
        }
    }
}

/// Lays things out in lines, starting a new one when the next won't fit.
private struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity, places = place(subviews, width)
        return CGSize(width: proposal.width ?? places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, box) in zip(subviews, place(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + box.minX, y: bounds.minY + box.minY), proposal: ProposedViewSize(box.size))
        }
    }

    private func place(_ subviews: Subviews, _ width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, tall: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += tall + spacing; tall = 0 }
            defer { x += size.width + spacing; tall = max(tall, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
