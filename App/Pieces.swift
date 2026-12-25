import SkiCore
import SwiftUI

// The parts every screen is made of. The mountain sits behind, and a sheet over it carries a title, a row of
// actions, a strip of numbers, then cards.

extension Color {
    /// Riding is red, lifts are dark and standing around is pale, on the map, in timelines and in totals.
    static let riding = Color(0xE23744, 0xFF5A63)
    static let lifting = Color(0x2E343B, 0xC9D1D9)
    static let resting = Color(0xC9D0D7, 0x4A535C)
    static let page = Color(0xE8EDF2, 0x12171C)
    static let card = Color(0xFFFFFF, 0x1D242B)
    /// Boxes inside a card.
    static let well = Color(0xF4F6F8, 0x29323A)
}

/// A number with its unit in small capitals, so "5,080 m" reads as the number first. "1h 12min" works too.
struct Amount: View {
    var text: String
    var style = Font.TextStyle.title3
    /// Runs up from nothing when it first appears.
    var counts = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var done = 0.0

    var body: some View {
        Figures(text: text, style: style, part: counts && !still ? done : 1)
            .onAppear { if counts, done == 0 { withAnimation(.timingCurve(0.12, 0.75, 0.2, 1, duration: 1.25)) { done = 1 } } }
            .accessibilityLabel(text)
    }

    private struct Figures: View, Animatable {
        var text: String
        var style: Font.TextStyle
        var part: Double
        nonisolated var animatableData: Double { get { part } set { part = newValue } }

        var body: some View {
            var out = Text(verbatim: "")
            var rest = Substring(text)
            while let first = rest.first {
                let unit = first.isLetter || first == "/"
                let piece = rest.prefix { ($0.isLetter || $0 == "/") == unit }
                out = out + Text(verbatim: unit ? piece.uppercased() : part >= 1 ? String(piece) : scaled(piece))
                    .font(.system(unit ? small : style, weight: unit ? .heavy : .bold))
                rest = rest.dropFirst(piece.count)
            }
            return out.monospacedDigit().lineLimit(1)
        }

        private var small: Font.TextStyle {
            switch style {
            case .largeTitle: .headline
            case .title, .title2: .subheadline
            case .title3: .caption
            default: .caption2
            }
        }

        /// The same number part of the way there, written the same way.
        private func scaled(_ s: Substring) -> String {
            let point = Locale.current.decimalSeparator ?? ".", digits = s.filter { $0.isNumber || String($0) == point }
            guard let value = Double(digits.replacing(point, with: ".")) else { return String(s) }
            let places = digits.firstIndex { String($0) == point }.map { digits.distance(from: $0, to: digits.endIndex) - 1 } ?? 0
            let edge = s.prefix { $0.isWhitespace }, end = s.reversed().prefix { $0.isWhitespace }
            return edge + (value * part).formatted(.number.precision(.fractionLength(places))) + String(end)
        }
    }
}

/// Uncovers what's in it from left to right, once.
struct Wipe<Inside: View>: View {
    @ViewBuilder var inside: Inside
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var on = false

    var body: some View {
        inside.mask(alignment: .leading) { Rectangle().scaleEffect(x: on || still ? 1 : 0, anchor: .leading) }
            .onAppear { withAnimation(.smooth(duration: 1.1).delay(0.3)) { on = true } }
    }
}

struct Stat: Identifiable {
    var value: String
    var name: String
    var symbol: String
    var tint: Color?
    var id: String { name }
}

/// The numbers that matter, side by side. It scrolls when there are more than fit.
struct StatStrip: View {
    var stats: [Stat]
    var counts = false
    /// Closes the gaps before it lets anything run off the edge.
    var fits = false

    var body: some View {
        if fits {
            ViewThatFits(in: .horizontal) { row(13); row(9); row(6); scrolling }.frame(maxWidth: .infinity, alignment: .leading)
        } else { scrolling }
    }

    private var scrolling: some View {
        ScrollView(.horizontal) { row(13) }.scrollIndicators(.hidden).scrollClipDisabled()
    }

    private func row(_ gap: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(stats.enumerated()), id: \.element.id) { i, s in
                if i > 0 { Divider().frame(height: 32).padding(.horizontal, gap) }
                VStack(alignment: .leading, spacing: 2) {
                    Amount(text: s.value, counts: counts).foregroundStyle(s.tint ?? .primary)
                    HStack(spacing: 4) {
                        Image(systemName: s.symbol).imageScale(.small).fontWeight(.semibold)
                        Text(s.name)
                    }
                    .font(.footnote).foregroundStyle(s.tint ?? .secondary).lineLimit(1)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// One of the actions across the top of a sheet: the main one is filled, the others tinted.
struct TileStyle: ButtonStyle {
    var main = false
    var tint = Color.accentColor
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(Stacked()).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(main ? Color(0xFFFFFF, 0x0B1117) : tint)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(main ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.13)), in: .rect(cornerRadius: 16))
            .opacity(enabled ? configuration.isPressed ? 0.8 : 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.95 : 1).animation(.snappy(duration: 0.18), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { !$0 && $1 }
            .contentShape(.rect)
    }

    private struct Stacked: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(spacing: 4) {
                configuration.icon.font(.title3.weight(.semibold)).frame(minHeight: 24)
                configuration.title.font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 6)
        }
    }
}

/// A choice of a few pages, as wide pills. The filled one is showing.
struct Pills<Value: Hashable>: View {
    let options: [(value: Value, name: String)]
    @Binding var selection: Value
    @Namespace private var space

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selection
                Button { withAnimation(.snappy(duration: 0.28)) { selection = o.value } } label: {
                    Text(o.name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .accentColor)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background {
                            RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.13))
                            if on { RoundedRectangle(cornerRadius: 12).fill(Color.accentColor).matchedGeometryEffect(id: "on", in: space) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A sheet's top row: a round close button, a centered title, and something round on the right.
struct SheetHeader<Trailing: View>: View {
    var title: String
    var detail: String?
    var close: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group { if let close { Button("Close", systemImage: "xmark", action: close).buttonStyle(RoundStyle()) } }.frame(minWidth: 46, alignment: .leading)
            VStack(spacing: 2) {
                Text(title).font(.title2.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.75)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 46)
            .accessibilityAddTraits(.isHeader)
            trailing.frame(minWidth: 46, alignment: .trailing)
        }
    }
}

struct RoundStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly).font(.headline).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.3))
            .frame(width: 46, height: 46)
            .background(Color.card, in: .circle)
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
            .opacity(configuration.isPressed ? 0.7 : 1).scaleEffect(configuration.isPressed ? 0.92 : 1).animation(.snappy(duration: 0.18), value: configuration.isPressed)
            .contentShape(.circle)
    }
}

/// A long tinted button, for what's at the end of a page.
struct WideStyle: ButtonStyle {
    var tint = Color.accentColor
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(tint).frame(maxWidth: .infinity, minHeight: 50)
            .background(tint.opacity(0.13), in: .rect(cornerRadius: 16))
            .opacity(enabled ? 1 : 0.4).scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.snappy(duration: 0.18), value: configuration.isPressed)
            .contentShape(.rect)
    }
}

/// A number you can open, two to a row inside a card.
struct StatWell: View {
    var stat: Stat
    var opens = false
    var counts = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Amount(text: stat.value, counts: counts)
                HStack(spacing: 4) { Image(systemName: stat.symbol).imageScale(.small); Text(stat.name) }.font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            if opens { Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(14)
        .background(Color.well, in: .rect(cornerRadius: 14))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// How the time went: riding, on lifts, and standing around.
struct TimeSplit: View {
    var riding, lifting, resting: TimeInterval
    var counts = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var on = false

    var body: some View {
        HStack {
            part(0, "figure.skiing.downhill", riding, "Riding", .riding, Color(0xFFFFFF, 0x14090A))
            part(1, "cablecar.fill", lifting, "On lifts", .lifting, Color(0xFFFFFF, 0x11161B))
            part(2, "cup.and.saucer.fill", resting, "Resting", .resting, Color(0x3A424A, 0xDDE3E8))
        }
        .onAppear { on = true }
    }

    private func part(_ i: Double, _ symbol: String, _ time: TimeInterval, _ name: String, _ color: Color, _ ink: Color) -> some View {
        let here = on || !counts || still
        return VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3).foregroundStyle(ink).frame(width: 46, height: 46).background(color, in: .circle)
                .scaleEffect(here ? 1 : 0.5)
            Amount(text: Show.span(time), style: .headline)
            Text(name).font(.footnote).foregroundStyle(.secondary)
        }
        .opacity(here ? 1 : 0).animation(.spring(duration: 0.5, bounce: 0.3).delay(0.2 + i * 0.13), value: here)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The day from left to right: red for each run, dark for each lift, gaps for everything else.
struct DayTimeline: View {
    var day: SkiDay
    var picked: Int?
    /// Where the replay or a finger is.
    var time: TimeInterval?

    var body: some View {
        let start = day.legs.first?.segment.start ?? day.start, end = max(start + 1, day.legs.last?.segment.end ?? day.end)
        Canvas { context, size in
            func x(_ t: TimeInterval) -> CGFloat { CGFloat((t - start) / (end - start)) * size.width }
            for leg in day.legs {
                let s = leg.segment, box = CGRect(x: x(s.start), y: size.height * 0.18, width: max(2, x(s.end) - x(s.start) - 1.5), height: size.height * 0.64)
                let color: Color = s.kind == .run ? .riding : s.kind == .lift ? .lifting : .resting
                context.fill(Path(roundedRect: box, cornerRadius: 2.5), with: .color(color.opacity(picked == nil || picked == leg.id ? s.inferred ? 0.35 : 1 : 0.25)))
            }
            if let time {
                context.fill(Path(roundedRect: CGRect(x: x(time) - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5), with: .color(.accentColor))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A trail or lift by name, looking like its sign on the hill.
struct TrailSign: View {
    var name: String
    var difficulty: Difficulty??
    var symbol = "cablecar.fill"

    var body: some View {
        let color = difficulty.map(\.color) ?? Color.lifting
        HStack(spacing: 0) {
            Group { if let difficulty { difficulty.sign } else { Image(systemName: symbol) } }
                .font(.callout).foregroundStyle(color).frame(minWidth: 34, minHeight: 34).background(Color.card)
            Text(name).font(.headline).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 12)
                .frame(minHeight: 34).background(color.opacity(0.12))
        }
        .background(Color.card)
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.35)) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(difficulty.map { "\(name), \($0.label)" } ?? name)
    }
}

extension View {
    /// A white card on the page.
    func cardBox(_ inset: CGFloat = 16) -> some View {
        padding(inset).frame(maxWidth: .infinity, alignment: .leading).background(Color.card, in: .rect(cornerRadius: 22))
    }
}
