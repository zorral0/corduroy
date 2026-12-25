import SkiCore
import SwiftUI

struct SeasonView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.dismiss) private var dismiss
    /// The one to open on.
    var start: Int?
    /// Opens on every season at once.
    var all = false
    /// The season shown, or nil for all of them.
    @State private var season: Int?
    @State private var chosen = false
    @State private var home: ResortPlace?
    /// Names of the trails already skied at that resort.
    @State private var skiedHere: Set<String> = []

    private var seasons: [Int] { Set(model.days.map(SeasonSummary.season)).sorted(by: >) }
    private var shown: Int? { chosen ? season : all ? nil : start ?? seasons.first }

    var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Button("Back", systemImage: "chevron.left") { dismiss() }.buttonStyle(RoundStyle())
                    Text(shown.map { SeasonSummary.label($0) } ?? "All Seasons").font(.title.weight(.heavy)).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                    Menu("Choose Season", systemImage: "calendar") {
                        Picker("Season", selection: Binding(get: { shown }, set: { season = $0; chosen = true })) {
                            ForEach(seasons, id: \.self) { Text(SeasonSummary.label($0)).tag(Int?.some($0)) }
                            Text("All Seasons").tag(Int?.none)
                        }
                    }
                    .buttonStyle(RoundStyle()).disabled(model.days.isEmpty)
                }
                .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 10)
                if model.days.isEmpty {
                    ContentUnavailableView("No season yet", systemImage: "chart.bar",
                                           description: Text("Record or import a day, and your totals, favorite trails and best days collect here."))
                } else {
                    ScrollView { content(SeasonSummary(model.days.filter { shown == nil || SeasonSummary.season(of: $0) == shown })).page() }
                        .scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.page)
            .toolbar(.hidden, for: .navigationBar)
            .task(id: model.days.count) { await lookHome() }
    }

    private func content(_ s: SeasonSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            (type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                if let shown, s.days > 0 {
                    Button("Play It Back", systemImage: "play.fill") { model.year = shown }.buttonStyle(TileStyle(main: true))
                    NavigationLink { Highlights(season: shown) } label: { Label("Highlights", systemImage: "star.fill") }.buttonStyle(TileStyle())
                }
                if let home {
                    NavigationLink { TrailChecklist(resort: home, skied: skiedHere) } label: { Label("Trails Left", systemImage: "checklist") }.buttonStyle(TileStyle())
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            StatStrip(stats: s.strip, counts: true).padding(.vertical, 4)
            BestsCard(summary: s, open: open)
            if !s.trails.isEmpty {
                SignsCard(title: "Trails", signs: s.trails) {
                    if s.trails.count > 5 { more("All \(s.trails.count) trails") { AllSigns(title: "Trails", signs: s.trails) } }
                }
            }
            if !s.lifts.isEmpty {
                SignsCard(title: "Lifts", signs: s.lifts, lifts: true) {
                    if s.lifts.count > 5 { more("All \(s.lifts.count) lifts") { AllSigns(title: "Lifts", signs: s.lifts, lifts: true) } }
                }
            }
            if s.resorts.count > 1 {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Resorts").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(s.resorts) { t in LabeledContent(t.name) { Text(t.count == 1 ? "1 day" : "\(t.count) days").monospacedDigit() } }
                }
                .cardBox()
            }
            // Keyed by season, so each one keeps its own price.
            if let shown, s.days > 0 { PassCard(season: shown, days: s.days).id(shown) }
        }
    }

    private func more(_ title: String, _ page: () -> some View) -> some View {
        NavigationLink(destination: page()) {
            HStack { Text(title).font(.body.weight(.medium)); Spacer(); Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary) }
                .frame(minHeight: 44).contentShape(.rect)
        }
    }

    private func open(_ day: SkiDay) {
        model.show(day)
    }

    private func lookHome() async {
        guard let place = await model.home() else { home = nil; return }
        skiedHere = await model.skied(at: place)
        home = place
    }
}

private struct AllSigns: View {
    let title: String
    let signs: [SeasonSummary.Tally]
    var lifts = false
    @State private var search = ""

    var body: some View {
        let found = signs.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(found) { t in
                    HStack {
                        TrailSign(name: t.name, difficulty: lifts ? nil : .some(t.difficulty))
                        Spacer(minLength: 12)
                        Text("\(t.count)×").font(.headline).monospacedDigit().foregroundStyle(.secondary).accessibilityLabel(t.count == 1 ? "once" : "\(t.count) times")
                    }
                }
            }
            .cardBox().page()
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        .background(Color.page)
        .searchable(text: $search)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

/// What the season's pass has come down to for each day out.
private struct PassCard: View {
    let days: Int
    @AppStorage private var price: Double
    @FocusState private var typing: Bool

    init(season: Int, days: Int) {
        self.days = days
        _price = AppStorage(wrappedValue: 0, "pass-\(season)")
    }

    private var money: FloatingPointFormatStyle<Double>.Currency { .currency(code: Locale.current.currency?.identifier ?? "USD") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Season pass").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("What you paid") {
                TextField("What you paid", value: Binding(get: { price > 0 ? price : nil }, set: { price = max(0, $0 ?? 0) }),
                          format: money.precision(.fractionLength(0...2)), prompt: Text("Add"))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit().focused($typing)
                    .padding(.horizontal, 12).frame(minHeight: 44).background(Color.well, in: .rect(cornerRadius: 12)).frame(maxWidth: 180)
            }
            if price > 0 { LabeledContent("Each day so far") { Text((price / Double(days)).formatted(money)).font(.headline).monospacedDigit().foregroundStyle(Color.primary) } }
        }
        .cardBox()
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { if typing { Spacer(); Button("Done") { typing = false } } }
        }
    }
}
