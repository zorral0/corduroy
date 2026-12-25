import Charts
import SkiCore
import SwiftUI

extension HeartZone {
    var name: String { ["Light", "Easy", "Steady", "Hard", "All out"][rawValue] }
    /// One red that gets stronger. Green, blue and black are taken by the trails.
    var color: Color { Color.riding.opacity([0.18, 0.36, 0.56, 0.78, 1][rawValue]) }
}

func bpm(_ rate: Double) -> String { "\(Int(rate.rounded())) bpm" }

/// Beside the GPS while recording, once there's a heartbeat to show.
struct HeartPill: View {
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            if let rate = Pulse.shared.now {
                HStack(spacing: 6) {
                    Image(systemName: "heart.fill").foregroundStyle(Color.riding).symbolEffect(.bounce, options: .speed(1.4), value: still ? 0 : Pulse.shared.latest?.time ?? 0)
                    Text("\(Int(rate.rounded()))").monospacedDigit().contentTransition(.numericText()).animation(.snappy, value: rate)
                }
                .font(.footnote.weight(.bold)).padding(.horizontal, 12).frame(height: 32).floating(in: .capsule)
                .accessibilityElement().accessibilityLabel("Heart rate \(bpm(rate))")
            }
        }
    }
}

// MARK: On the day page

/// Heart rate through the day, from the recording itself or Apple Health.
struct HeartSection: View {
    let day: SkiDay
    let readings: [HeartReading]
    let open: (Int) -> Void

    var body: some View {
        let most = Rider.shared.highest
        if let heart = HeartDay(readings, legs: day.legs, most: most) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Heart rate").font(.headline.weight(.bold)).accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: 0) {
                    figure("average", heart.average)
                    figure("highest", heart.highest)
                    if let r = heart.onRuns { figure("on runs", r) }
                    if let l = heart.onLifts { figure("on lifts", l) }
                }
                graph(most)
                zones(heart, most)
                if let drop = heart.recovery, drop >= 1 {
                    Label("It slows by \(Int(drop.rounded())) beats in the first minute after a run.", systemImage: "arrow.down.heart").font(.subheadline)
                }
                if let id = heart.hardestRun, let leg = day.legs.first(where: { $0.id == id }), let rate = readings.average(leg.segment.start, leg.segment.end) {
                    Button { open(id) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "flame.fill").foregroundStyle(Color.riding)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Hardest run: \(leg.title)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                                Text("\(bpm(rate)) on average").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(CardButton())
                }
            }
            .cardBox()
        }
    }

    private func figure(_ name: String, _ rate: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Amount(text: "\(Int(rate.rounded()))", style: .title3)
            Text(name).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .ignore).accessibilityLabel("\(bpm(rate)) \(name)")
    }

    private struct Dot: Identifiable { var id: Double; var rate: Double; var part: Int }

    /// A few hundred averages, split where nothing came in for a while, so a gap doesn't get a line drawn across it.
    private var dots: [Dot] {
        guard let first = readings.first?.time, let last = readings.last?.time else { return [] }
        let step = max(10, (last - first) / 260)
        var out: [Dot] = [], part = 0
        for t in stride(from: first, through: last, by: step) {
            guard let rate = readings.average(t, t + step) else { part += 1; continue }
            out.append(Dot(id: t + step / 2, rate: rate, part: part))
        }
        return out
    }

    private func graph(_ most: Double) -> some View {
        let dots = dots, low = (dots.map(\.rate).min() ?? 60) - 6, high = (dots.map(\.rate).max() ?? 160) + 6
        func at(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: t) }
        return Chart {
            ForEach(day.runs) { leg in
                RectangleMark(xStart: .value("Start", at(leg.segment.start)), xEnd: .value("End", at(leg.segment.end)), yStart: .value("Low", low), yEnd: .value("High", high))
                    .foregroundStyle(Color.riding.opacity(0.1))
            }
            ForEach(dots) { d in
                LineMark(x: .value("Time", at(d.id)), y: .value("Heart rate", d.rate), series: .value("Part", d.part))
                    .foregroundStyle(Color.riding).lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)).interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: low...high).chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisGridLine(); AxisValueLabel(format: hours) } }
        .frame(height: 130).accessibilityElement().accessibilityLabel("Heart rate through the day. Runs are shaded.")
    }

    private var hours: Date.FormatStyle {
        var f = Date.FormatStyle(date: .omitted, time: .shortened)
        f.timeZone = day.timeZone
        return f
    }

    private func zones(_ heart: HeartDay, _ most: Double) -> some View {
        let longest = heart.zones.values.max() ?? 1
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
            ForEach(HeartZone.allCases.reversed(), id: \.self) { z in
                let time = heart.zones[z] ?? 0, r = z.range(most: most)
                GridRow {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(z.name).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                        Text(r.from == nil ? "below \(r.to! + 1)" : r.to == nil ? "\(r.from!) and up" : "\(r.from!)–\(r.to!)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    GeometryReader { g in
                        Capsule().fill(z.color).frame(width: max(time > 0 ? 6 : 0, g.size.width * time / longest), height: 10).frame(maxHeight: .infinity, alignment: .center)
                    }
                    Text(time >= 60 ? Show.span(time) : time > 0 ? "<1min" : "–").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Said once, where the heart rate would be, until something is set up.
struct HeartInvitation: View {
    @Environment(AppModel.self) private var model
    @State private var setting = false

    var body: some View {
        if !Health.shared.isOn, Pulse.shared.strap.chosen == nil {
            Button { setting = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "heart.fill").font(.title3).foregroundStyle(Color.riding).frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Add heart rate and workouts").font(.headline).foregroundStyle(Color.primary)
                        Text("From Apple Watch, AirPods Pro 3 or a strap").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .cardBox().contentShape(.rect)
            }
            .buttonStyle(Press()).sheet(isPresented: $setting) { HealthPage() }
        }
    }
}

// MARK: Setting it up

struct HealthPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var added: String?

    private var strap: Strap { Pulse.shared.strap }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(title: "Heart and Health", close: { dismiss() }) { Color.clear.frame(width: 46, height: 46).accessibilityHidden(true) }
                if Health.available { HealthToggle().cardBox() }
                if WristLink.shared.watch != .none { watch.cardBox() }
                sensors.cardBox()
                you.cardBox()
                if Health.shared.isOn, !model.days.isEmpty { earlier.cardBox() }
            }
            .padding(16)
        }
        .scrollIndicators(.hidden).background(Color.page).presentationDragIndicator(.visible)
        .task { await Health.shared.askForNew(); if strap.chosen != nil { strap.connect() } }
        .onDisappear {
            strap.stopLooking()
            // No reason to hold a connection when nothing is being recorded.
            if model.recorder.phase == .idle { strap.disconnect() }
        }
        .onChange(of: Health.shared.isOn) { if model.recorder.phase == .recording { Pulse.shared.carryOn(anew: false) } }
    }

    private var watch: some View {
        let link = WristLink.shared
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "applewatch").font(.title2).foregroundStyle(Color.riding).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("Apple Watch").font(.headline)
                Text(link.watch == .withoutApp ? "Corduroy isn’t on your watch yet. Open the Watch app on this iPhone, scroll down to Corduroy and tap Install."
                     : !Health.shared.isOn ? "Turn on Apple Health above, and your watch measures your heart rate while this iPhone records."
                     : link.isOn ? "Sending your heart rate now." : "Starts by itself when you press Record here. Your runs and speed show on it too.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var sensors: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Strap or sports watch").font(.headline).accessibilityAddTraits(.isHeader)
            if let one = strap.chosen {
                HStack(spacing: 12) {
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        let rate = strap.state == .connected ? Pulse.shared.now : nil
                        HStack(spacing: 12) {
                            Image(systemName: rate == nil ? "heart" : "heart.fill").font(.title2).foregroundStyle(Color.riding).frame(width: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(one.name).font(.body.weight(.semibold))
                                Text(rate.map { "Reading \(bpm($0))" } ?? status).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 4)
                    Button("Forget") { strap.forget() }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.riding).frame(minHeight: 44).contentShape(.rect)
                }
            } else {
                ForEach(strap.found) { f in
                    Button { strap.choose(f) } label: {
                        HStack { Image(systemName: "heart.fill").foregroundStyle(Color.riding); Text(f.name).foregroundStyle(Color.primary); Spacer(); Text("Connect").font(.subheadline.weight(.semibold)) }
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(CardButton())
                }
                if strap.state == .looking {
                    HStack(spacing: 10) { ProgressView(); Text(strap.found.isEmpty ? "Looking. Wear it, so it wakes up." : "Still looking for others").font(.subheadline).foregroundStyle(.secondary) }.frame(minHeight: 44)
                } else {
                    Button("Find a Sensor", systemImage: "magnifyingglass") { strap.look() }.buttonStyle(WideStyle())
                    if strap.state == .off || strap.state == .refused { Text(status).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            Text("For anything that broadcasts heart rate over Bluetooth. Apple Watch, AirPods Pro 3 and Powerbeats Pro 2 don’t need this. With Apple Health on, they’re picked up while you record.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var status: String {
        switch strap.state {
        case .off: "Bluetooth is off. Turn it on in Control Center."
        case .refused: "Bluetooth isn’t allowed. Turn it on for Corduroy in the Settings app."
        case .connected: "Connected, waiting for a heartbeat"
        default: "Not in reach. It connects by itself when it is."
        }
    }

    private var you: some View {
        @Bindable var rider = Rider.shared
        let pounds = !Show.metric, unit = pounds ? 0.45359237 : 1
        return VStack(alignment: .leading, spacing: 12) {
            Text("About you").font(.headline).accessibilityAddTraits(.isHeader)
            Stepper(value: Binding(get: { rider.highest }, set: { rider.most = $0 }), in: 120...230, step: 1) {
                row("Highest heart rate", bpm(rider.highest))
            }
            Text(rider.most != nil ? "Your own number. The zones follow it." : rider.age != nil ? "Worked out from your age. Change it if you know better." : "A guess until you set it, or let Apple Health share your age. The zones follow it.")
                .font(.footnote).foregroundStyle(.secondary)
            Divider()
            Stepper(value: Binding(get: { ((rider.weight ?? 70) / unit).rounded() }, set: { rider.weight = $0 * unit }), in: pounds ? 60...440 : 30...200, step: 1) {
                row("Weight", rider.weight.map { "\(Int(($0 / unit).rounded())) \(pounds ? "lb" : "kg")" } ?? "Not set")
            }
            Text("Used to estimate the energy you burn when nothing measured it. It stays on this phone.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack { Text(name); Spacer(minLength: 8); Text(value).monospacedDigit().foregroundStyle(.secondary) }
    }

    private var earlier: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Earlier days").font(.headline).accessibilityAddTraits(.isHeader)
            Button { add() } label: { if adding { ProgressView() } else { Label("Add Them to Apple Health", systemImage: "heart.text.clipboard") } }.buttonStyle(WideStyle()).disabled(adding)
            Text(added ?? "Days already there, from Corduroy or another ski app, are left alone.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func add() {
        adding = true
        Task {
            var new = 0, others: [String: Int] = [:], before = 0, failed = 0
            for day in model.days {
                let store = model.store, track = await Task.detached { store.track(for: day) }.value
                do {
                    switch try await Health.shared.save(day, track: track, sport: [.snowboard, .splitboard].contains(day.gear) ? .snowboard : .ski, beats: HeartFile.read(model.heartFile(for: day.id))) {
                    case .added: new += 1
                    case .already: before += 1
                    case .by(let name): others[name, default: 0] += 1
                    case .nothing: failed += 1
                    }
                } catch { failed += 1 }
            }
            func days(_ n: Int) -> String { "\(n) \(n == 1 ? "day" : "days")" }
            added = ([new > 0 ? "Added \(days(new))." : nil, before > 0 ? "\(days(before)) already there." : nil]
                + others.sorted { $0.key < $1.key }.map { "\(days($0.value)) already there from \($0.key)." } + [failed > 0 ? "\(days(failed)) couldn’t be added." : nil]).compactMap { $0 }.joined(separator: " ")
            adding = false
        }
    }
}
