import SkiCore
import SwiftUI

/// Made for gloves: the Digital Crown turns the pages, and pressing the crown and side button together pauses.
struct WatchView: View {
    @Environment(WatchRecorder.self) private var recorder
    @Environment(Companion.self) private var companion

    var body: some View {
        if recorder.phase != .idle { DayPages() } else if companion.isOn { HillPages() } else { StartPage() }
    }
}

private struct StartPage: View {
    @Environment(WatchRecorder.self) private var recorder
    @Environment(Outbox.self) private var outbox

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                big("Ski", "figure.skiing.downhill", .ski)
                big("Snowboard", "figure.snowboarding", .snowboard)
                if let problem = recorder.problem {
                    Text(problem).font(.footnote)
                } else if outbox.waiting > 0 {
                    Text("^[\(outbox.waiting) day](inflect: true) waiting for your iPhone").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Corduroy")
        .task { await Companion.shared.askEarly() }
    }

    private func big(_ name: LocalizedStringKey, _ image: String, _ sport: Sport) -> some View {
        Button { Task { await recorder.start(sport) } } label: {
            Label(name, systemImage: image).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .foregroundStyle(.black)
    }
}

/// While the phone records. What it knows, and the heart rate only the watch can measure.
private struct HillPages: View {
    @Environment(Companion.self) private var companion

    var body: some View {
        TabView {
            VStack(alignment: .leading, spacing: 2) {
                Text(companion.isPaused ? "Paused" : companion.hill?.title ?? "Recording on iPhone").font(.headline).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Units.speedNumber(companion.isPaused ? 0 : companion.hill?.speed ?? 0)).font(.system(.largeTitle, weight: .bold)).monospacedDigit()
                    Text(Units.speedUnit).font(.title3)
                }
                Text("\(Units.height(companion.hill?.vertical ?? 0)) down").font(.body).monospacedDigit()
                Spacer(minLength: 0)
                HStack {
                    Label(companion.heartRate.map { "\(Int($0.rounded()))" } ?? "–", systemImage: "heart.fill").font(.title3).monospacedDigit()
                        .accessibilityLabel(companion.heartRate.map { "\(Int($0.rounded())) beats per minute" } ?? "No heart rate yet")
                    Spacer(minLength: 4)
                    if !companion.reachesPhone { Image(systemName: "iphone.slash").foregroundStyle(.secondary).accessibilityLabel("iPhone out of reach") }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Figure(name: "Runs", value: "\(companion.hill?.runs ?? 0)")
                Figure(name: "Top speed", value: Units.speed(companion.hill?.topSpeed ?? 0))
                Text("Pause and finish on your iPhone.").font(.footnote).foregroundStyle(.secondary)
                Button("Stop Heart Rate") { companion.stop() }.font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .tabViewStyle(.verticalPage)
    }
}

private struct Figure: View {
    let name: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(name).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DayPages: View {
    @Environment(WatchRecorder.self) private var recorder
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            NowPage().tag(0)
            TotalsPage().tag(1)
            ControlsPage().tag(2)
        }
        .tabViewStyle(.verticalPage)
        .onChange(of: recorder.phase) { if recorder.phase == .recording { page = 0 } }
    }
}

private struct NowPage: View {
    @Environment(WatchRecorder.self) private var recorder

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(headline).font(.headline).lineLimit(1)
            // On a lift, how the last run went matters more than how fast the chair is.
            if let run = recorder.lastRun {
                Text(Units.height(run.vertical)).font(.system(.largeTitle, weight: .bold)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
                Text("Top speed \(Units.speed(run.topSpeed))").font(.body).monospacedDigit()
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Units.speedNumber(recorder.speed)).font(.system(.largeTitle, weight: .bold)).monospacedDigit()
                    Text(Units.speedUnit).font(.title3)
                }
                Text("\(Units.height(recorder.vertical)) down").font(.body).monospacedDigit()
            }
            Spacer(minLength: 0)
            if let problem = recorder.problem {
                Text(problem).font(.footnote)
            } else {
                Label(recorder.heartRate.map { "\(Int($0.rounded()))" } ?? "–", systemImage: "heart.fill")
                    .font(.title3).monospacedDigit()
                    .accessibilityLabel(recorder.heartRate.map { "\(Int($0.rounded())) beats per minute" } ?? "No heart rate yet")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var headline: String {
        switch recorder.phase {
        case .paused: "Paused"
        case .saving: "Saving"
        default:
            if recorder.lastRun != nil { "Run \(recorder.runs.count)" }
            else if recorder.refused { "Location is off" }
            else if !recorder.hasPlace { "Finding you" }
            else {
                switch recorder.current {
                case .run: "Run \(recorder.runs.count)"
                case .lift: "On a lift"
                case .climb: "Climbing"
                case nil: "Stopped"
                }
            }
        }
    }
}

private struct TotalsPage: View {
    @Environment(WatchRecorder.self) private var recorder

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Figure(name: "Runs", value: "\(recorder.runs.count)")
            Figure(name: "Vertical", value: Units.height(recorder.vertical))
            Figure(name: "Top speed", value: Units.speed(recorder.topSpeed))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct ControlsPage: View {
    @Environment(WatchRecorder.self) private var recorder
    @State private var finishing = false

    var body: some View {
        VStack(spacing: 10) {
            Button { recorder.togglePause() } label: { wide(recorder.phase == .paused ? "Resume" : "Pause") }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
            Button { finishing = true } label: { wide("Finish") }
                .buttonStyle(.bordered)
        }
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .disabled(recorder.phase == .saving)
        .confirmationDialog("Finish for the day?", isPresented: $finishing) {
            Button("Save Day") { Task { await recorder.finish() } }
            Button("Keep Recording", role: .cancel) {}
        }
    }

    private func wide(_ name: LocalizedStringKey) -> some View {
        Text(name).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 56)
    }
}
