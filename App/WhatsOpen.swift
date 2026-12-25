import SkiCore
import SwiftUI
import WebKit

/// On the map: how much is open, or a way to say so.
struct StatusPill: View {
    let mountain: Mountain
    let act: () -> Void

    var body: some View {
        let lines = mountain.status.map { Array($0.trails.values) } ?? [], open = lines.filter { $0.state == .open }.count, closed = lines.filter { $0.state == .closed }.count
        Button(action: act) {
            HStack(spacing: 10) {
                if mountain.coverage == .asking { ProgressView().controlSize(.small); Text("Checking what’s open") }
                else if open + closed == 0 { Label("Mark What’s Open", systemImage: "checklist") }
                else {
                    count(open, .open)
                    count(closed, .closed)
                }
            }
            .font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(Color.primary).lineLimit(1).fixedSize()
            .padding(.horizontal, 14).frame(height: 34).floating(in: .capsule)
            // The pill is slim, but a glove isn't.
            .padding(.vertical, 5).contentShape(.rect).padding(.vertical, -5)
        }
        .buttonStyle(Press())
        .accessibilityLabel(open + closed == 0 ? "Mark what’s open" : "\(open) trails open, \(closed) closed").accessibilityHint("Shows the list")
    }

    private func count(_ n: Int, _ state: OpenState) -> some View {
        HStack(spacing: 5) { Image(systemName: state.symbol).foregroundStyle(state.color); Text("\(n) \(state == .open ? "open" : "closed")") }
    }
}

/// Every lift and trail with whether it's running today. Tick what's open, then close the rest in one go.
struct StatusSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var mountain: Mountain
    @State private var search = ""
    @State private var reading = false
    @State private var taps = 0

    private struct Row: Identifiable { var id: String; var name: String; var isLift: Bool; var number: String?; var difficulty: Difficulty?; var line: MountainStatus.Line? }

    var body: some View {
        let all = rows, open = all.filter { $0.line?.state == .open }.count, begun = Set(all.filter { $0.line?.state == .open }.map(\.isLift))
        // Someone who only ticked trails hasn't said a thing about the lifts.
        let unknown = all.filter { ($0.line?.state ?? .unknown) == .unknown && begun.contains($0.isLift) }
        VStack(spacing: 12) {
            SheetHeader(title: "What’s Open", detail: mountain.report == nil ? "Your marks, until midnight" : "Today", close: { dismiss() }) {
                Menu {
                    Button("Everything Is Open", systemImage: "checkmark.circle") { mark(all, .open) }
                    Button("Everything Is Closed", systemImage: "xmark.circle") { mark(all, .closed) }
                    if all.contains(where: { $0.line?.byHand == true }) { Divider(); Button("Remove All Marks", systemImage: "eraser", role: .destructive) { mark(all, nil) } }
                } label: { Label("Mark Everything", systemImage: "ellipsis") }.buttonStyle(RoundStyle())
            }
            if mountain.reportPage != nil, mountain.report == nil {
                Text("Open the resort’s report, copy it and paste it. Every run fills in at once.")
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
            }
                HStack(spacing: 10) {
                    if mountain.reportPage != nil { Button("Resort’s Report", systemImage: "checklist") { reading = true }.buttonStyle(TileStyle(main: mountain.report == nil)) }
                    Button(open == 0 || unknown.isEmpty ? "Close the Rest" : "Close the Other \(unknown.count)", systemImage: "xmark") { mark(unknown, .closed) }
                        .buttonStyle(TileStyle(tint: OpenState.closed.color)).disabled(open == 0 || unknown.isEmpty)
                }
                SearchField(prompt: "Name or number", text: $search)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if open == 0, mountain.report == nil, search.isEmpty {
                        Text("Tap everything that’s open, then close the rest. Tap again to change one.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
                    }
                    section("Lifts", all.filter(\.isLift))
                    section("Trails", all.filter { !$0.isLift })
                    if let credit = mountain.report?.credit { Text(credit).font(.footnote).foregroundStyle(.secondary).padding(4) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .background(Color.page).presentationDetents([.large]).presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: taps)
        .onAppear { mountain.marking = true }
        .onDisappear {
            mountain.marking = false
            // Whoever just went through the list wants to see it on the mountain.
            if taps > 0, mountain.status != nil { mountain.showsStatus = true }
            // With nothing marked the map would look the same, switched on or not.
            if mountain.status == nil { mountain.showsStatus = false }
        }
        .sheet(isPresented: $reading) {
            if let page = mountain.reportPage { ReportPage(url: page) { take($0) } }
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [Row]) -> some View {
        let shown = rows.filter { search.isEmpty || $0.name.localizedStandardContains(search) || $0.number == search }
        if !shown.isEmpty {
            HStack {
                Text(title).font(.headline.weight(.heavy))
                Spacer()
                Text("\(rows.filter { $0.line?.state == .open }.count) of \(rows.count) open").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.top, 8).padding(.horizontal, 4)
            LazyVStack(spacing: 0) {
                ForEach(shown) { r in
                    Button { mark([r], r.line?.state == .open ? .closed : .open) } label: { label(r) }.buttonStyle(CardButton())
                    if r.id != shown.last?.id { Divider().padding(.leading, 40) }
                }
            }
            .padding(.horizontal, 14).background(Color.card, in: .rect(cornerRadius: 22))
        }
    }

    private func label(_ r: Row) -> some View {
        let state = r.line?.state ?? .unknown
        return HStack(spacing: 12) {
            Group {
                if r.isLift { Image(systemName: "cablecar.fill").foregroundStyle(.secondary) } else if state == .closed { Image(systemName: "circle.fill").foregroundStyle(.tertiary).accessibilityHidden(true) }
                else { r.difficulty.sign.foregroundStyle(r.difficulty.color).accessibilityLabel(r.difficulty.label) }
            }
            .font(.footnote).frame(width: 28)
            HStack(spacing: 6) {
                if let n = r.number { Text(n).monospacedDigit().foregroundStyle(.secondary) }
                Text(r.name).fontWeight(.medium).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 4)
            if state != .unknown { Text(state.words).font(.subheadline.weight(.semibold)).foregroundStyle(state.color) }
            Image(systemName: state == .unknown ? "circle" : state.symbol + ".circle.fill").font(.title2)
                .foregroundStyle(state == .unknown ? AnyShapeStyle(.tertiary) : AnyShapeStyle(state.color)).contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
        }
        .frame(minHeight: 52).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityValue(state == .unknown ? "Not marked" : "")
    }

    /// Fills everything in from the report, then goes straight to the mountain to show it.
    private func take(_ text: String) -> Bool {
        guard mountain.fill(from: text) else { return false }
        taps += 1
        Task { try? await Task.sleep(for: .milliseconds(600)); dismiss() }
        return true
    }

    private func mark(_ rows: [Row], _ state: OpenState?) {
        taps += 1
        withAnimation(.snappy(duration: 0.2)) { mountain.mark(trails: Set(rows.filter { !$0.isLift }.map(\.name)), lifts: Set(rows.filter(\.isLift).map(\.name)), as: state) }
    }

    private var rows: [Row] {
        guard let map = mountain.map else { return [] }
        let lifts = Set(map.lifts.compactMap(\.name)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { Row(id: "l" + $0, name: $0, isLift: true, line: mountain.status?.lifts[$0]) }
        let trails = Dictionary(grouping: map.trails.filter { $0.name != nil }, by: { $0.name! }).map { name, pieces in
            Row(id: "t" + name, name: name, isLift: false, number: pieces.lazy.compactMap(\.number).first, difficulty: pieces.lazy.compactMap(\.difficulty).first, line: mountain.status?.trails[name])
        }
        // In the order of the trail map and the resort's own list, numbers first.
        return lifts + trails.sorted { a, b in
            switch (a.number, b.number) {
            case (let x?, let y?) where x != y: x.localizedStandardCompare(y) == .orderedAscending
            case (_?, nil): true
            case (nil, _?): false
            default: a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

/// The resort's own report, opened, copied and pasted by whoever is reading it. Safari on a phone has no Select All for a page, so this adds one.
/// The app only ever sees what was pasted: resorts let people copy a page for themselves, and don't let software read it for them.
private struct ReportPage: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    /// Whether there was anything in it.
    let fill: (String) -> Bool
    @State private var page = PageHolder()
    @State private var selected = false
    /// Only once something was copied here. An older report could still be waiting to be pasted.
    @State private var copied = false
    @State private var empty = false

    var body: some View {
        VStack(spacing: 0) {
            // Up here, because the phone's own Copy menu shows at the bottom of the page.
            VStack(spacing: 12) {
                SheetHeader(title: "Resort’s Report", detail: url.host()?.replacing("www.", with: ""), close: { dismiss() }) {
                    Button("Load Again", systemImage: "arrow.clockwise") { selected = false; copied = false; empty = false; page.view.reload() }.buttonStyle(RoundStyle())
                }
                Text(empty ? "There were no runs in that. Wait until the list shows, then try again." : copied ? "Paste it to fill in every run." : selected ? "Now tap Copy." : "Once the runs show, select the whole page.")
                    .font(.subheadline).foregroundStyle(empty ? OpenState.closed.color : .secondary).multilineTextAlignment(.center).contentTransition(.opacity)
                HStack(spacing: 10) {
                    Button("Select All") { empty = false; page.view.becomeFirstResponder(); page.view.selectAll(nil); selected = true }.buttonStyle(WideStyle()).disabled(page.loading)
                    PasteControl(take: take).frame(maxWidth: .infinity).frame(height: 50).opacity(copied ? 1 : 0.4).allowsHitTesting(copied).accessibilityHidden(!copied)
                }
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            WebPage(view: page.view).ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) { if page.loading { ProgressView().padding(16).floating(in: .circle).padding(.top, 20) } }
        }
        .background(Color.page).presentationDetents([.large]).interactiveDismissDisabled()
        .animation(.smooth(duration: 0.25), value: selected).animation(.smooth(duration: 0.25), value: copied).animation(.smooth(duration: 0.25), value: empty)
        .task { page.open(url) }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in copied = true }
    }

    private func take(_ text: String) {
        if fill(text) { dismiss() } else { empty = true; selected = false; copied = false }
    }
}

@MainActor @Observable private final class PageHolder {
    @ObservationIgnored let view = WKWebView()
    private(set) var loading = false
    @ObservationIgnored private var watch: NSKeyValueObservation?

    func open(_ url: URL) {
        guard watch == nil else { return }
        watch = view.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in MainActor.assumeIsolated { self?.loading = view.isLoading } }
        view.allowsBackForwardNavigationGestures = true
        if url.isFileURL { view.loadFileURL(url, allowingReadAccessTo: url) } else { view.load(URLRequest(url: url)) }
    }
}

/// The phone's own Paste button, the only kind that doesn't ask for permission first, at the size of the buttons beside it.
private struct PasteControl: UIViewRepresentable {
    let take: (String) -> Void

    final class Target: UIView {
        var take: (String) -> Void = { _ in }
        override func paste(itemProviders: [NSItemProvider]) {
            guard let text = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
            _ = text.loadObject(ofClass: NSString.self) { [weak self] s, _ in
                let words = s as? String ?? ""
                Task { @MainActor in self?.take(words) }
            }
        }
    }

    func makeUIView(context: Context) -> Target {
        let look = UIPasteControl.Configuration()
        look.displayMode = .iconAndLabel; look.cornerStyle = .fixed; look.cornerRadius = 16
        look.baseBackgroundColor = UIColor(Color.accentColor); look.baseForegroundColor = UIColor(Color(0xFFFFFF, 0x0B1117))
        let target = Target(), button = UIPasteControl(configuration: look)
        target.pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        button.target = target; button.frame = target.bounds; button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        target.addSubview(button)
        return target
    }
    func updateUIView(_ target: Target, context: Context) { target.take = take }
}

private struct WebPage: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
