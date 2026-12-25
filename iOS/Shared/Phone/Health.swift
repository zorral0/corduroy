import HealthKit
import SkiCore
import SwiftUI

extension HKUnit { static let beats = HKUnit.count().unitDivided(by: .minute()) }

/// What the numbers depend on: how fast your heart goes at most, and what you weigh. Kept on this phone only.
@MainActor @Observable final class Rider {
    static let shared = Rider()

    /// Set by hand, or nil to work it out from your age.
    var most: Double? { didSet { UserDefaults.standard.set(most, forKey: "mostHeart") } }
    var weight: Double? { didSet { UserDefaults.standard.set(weight, forKey: "weight") } }
    var age: Int? { didSet { UserDefaults.standard.set(age, forKey: "age") } }

    private init() {
        let d = UserDefaults.standard
        most = d.object(forKey: "mostHeart") as? Double
        weight = d.object(forKey: "weight") as? Double
        age = d.object(forKey: "age") as? Int
    }

    var highest: Double { most ?? age.map { Double(220 - $0) } ?? 190 }
}

/// Saves days to Apple Health and reads heart rate back. Does nothing, and asks for nothing, until it's turned on.
@MainActor @Observable final class Health {
    static let shared = Health()

    enum Saved: Equatable { case added, already, by(String), nothing }

    private(set) var isOn = UserDefaults.standard.bool(forKey: "health")
    @ObservationIgnored private let store = HKHealthStore()
    /// The workout running beside a recording, a `LiveWorkout`. Before iOS 26 an iPhone couldn't run one.
    @ObservationIgnored private var running: AnyObject?
    @ObservationIgnored private var beginning = false
    /// A recording is going on, not resting.
    @ObservationIgnored private var going = false
    /// Days on their way to Apple Health right now.
    @ObservationIgnored private var busy: Set<UUID> = []

    static var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private static let writes: Set<HKSampleType> = [.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.distanceDownhillSnowSports), HKQuantityType(.activeEnergyBurned), HKQuantityType(.heartRate)]
    private static let reads: Set<HKObjectType> = [.workoutType(), HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKQuantityType(.bodyMass), HKCharacteristicType(.dateOfBirth)]

    /// Asks for permission the first time.
    func turnOn() async throws {
        try await store.requestAuthorization(toShare: Self.writes, read: Self.reads)
        isOn = store.authorizationStatus(for: .workoutType()) == .sharingAuthorized
        UserDefaults.standard.set(isOn, forKey: "health")
        if isOn { await learn(); await settle() }
    }

    func turnOff() {
        discard()
        isOn = false
        UserDefaults.standard.set(false, forKey: "health")
    }

    /// An update can need something Apple Health hasn't been asked about yet. iOS shows nothing when there's nothing new.
    func askForNew() async {
        guard isOn, UIApplication.shared.applicationState == .active,
              (try? await store.statusForAuthorizationRequest(toShare: Self.writes, read: Self.reads)) == .shouldRequest else { return }
        try? await store.requestAuthorization(toShare: Self.writes, read: Self.reads)
        await learn()
    }

    /// The very first workout makes iOS open the Settings app, to ask whether it may be used while the phone is locked.
    /// So a workout is started and dropped right away, or that would happen at the lift with gloves on.
    private func settle() async {
        guard #available(iOS 26, *), running == nil, let first = try? HKWorkoutSession(healthStore: store, configuration: Self.kind(.ski)) else { return }
        let live = LiveWorkout(first, Self.kind(.ski), store)
        first.startActivity(with: .now)
        try? await live.builder.beginCollection(at: .now)
        live.discard()
    }

    /// Weight and age, if Apple Health has them and may tell.
    private func learn() async {
        let born = try? store.dateOfBirthComponents()
        if let year = born?.year { Rider.shared.age = Calendar.current.component(.year, from: .now) - year - (hadBirthday(born) ? 0 : 1) }
        let look = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(.bodyMass))], sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        if let kilograms = (try? await look.result(for: store))?.first?.quantity.doubleValue(for: .gramUnit(with: .kilo)), kilograms > 20 { Rider.shared.weight = kilograms }
    }

    private func hadBirthday(_ born: DateComponents?) -> Bool {
        let now = Calendar.current.dateComponents([.month, .day], from: .now)
        guard let m = born?.month, let d = born?.day, let nm = now.month, let nd = now.day else { return true }
        return (nm, nd) >= (m, d)
    }

    // MARK: While recording

    /// Call as soon as the app starts.
    func listen() { WristLink.shared.listen(store) }

    /// Runs a workout beside the recording: on the watch if there is one, which measures best, or else on the phone.
    /// Either makes heart rate come in, and energy. The recording never waits for it and never depends on it.
    func begin(_ sport: Sport, restored: Bool) async {
        guard isOn else { return }
        going = true
        guard !beginning, !WristLink.shared.resume() else { return }
        if #available(iOS 26, *), let live = running as? LiveWorkout { live.session.resume(); return }
        beginning = true
        defer { beginning = false }
        if await WristLink.shared.ask(Self.kind(sport), store) { return }
        // Asking the watch takes a moment, in which the day may have been paused or ended.
        guard going, #available(iOS 26, *) else { return }
        // After a crash the workout goes on without us, and can be taken over again.
        if restored, let old = await leftOver() {
            running = old
            if old.session.state == .paused { old.session.resume() }
            return
        }
        guard let new = try? HKWorkoutSession(healthStore: store, configuration: Self.kind(sport)) else { return }
        let live = LiveWorkout(new, Self.kind(sport), store)
        running = live
        let now = Date.now
        new.startActivity(with: now)
        do { try await live.builder.beginCollection(at: now) } catch { new.end(); running = nil }
    }

    /// The watch is measuring now, so the phone's own workout can go.
    func watchJoined() {
        guard isOn, #available(iOS 26, *) else { return }
        let live = running as? LiveWorkout
        running = nil
        if let live { live.discard() } else { Task { await leftOver()?.discard() } }
    }

    func pause() {
        going = false
        WristLink.shared.pause()
        guard #available(iOS 26, *) else { return }
        (running as? LiveWorkout)?.session.pause()
    }

    /// The recording was thrown away, so the workout goes too. Left alone, it would run on and end up in the next one.
    func discard() {
        going = false
        _ = WristLink.shared.finish()
        guard isOn, #available(iOS 26, *) else { return }
        let live = running as? LiveWorkout
        running = nil
        if let live { live.discard() } else { Task { await leftOver()?.discard() } }
    }

    /// A workout still going from before the app was closed or crashed.
    @available(iOS 26, *) private func leftOver() async -> LiveWorkout? {
        guard let old = try? await store.recoverActiveWorkoutSession() else { return nil }
        return LiveWorkout(old, old.workoutConfiguration, store)
    }

    // MARK: Saving

    private static func kind(_ sport: Sport) -> HKWorkoutConfiguration {
        let kind = HKWorkoutConfiguration()
        kind.activityType = sport == .ski ? .downhillSkiing : .snowboarding
        kind.locationType = .outdoor
        return kind
    }

    private func mayWrite(_ type: HKSampleType) -> Bool { store.authorizationStatus(for: type) == .sharingAuthorized }

    /// Saves the day as a workout with its route, unless it's there already. Days from the watch are, because the watch saves its own.
    /// `recorded` is for the day that was just recorded, which ends the workout running beside it. Any other day leaves that one alone.
    @discardableResult func save(_ day: SkiDay, track: [TrackPoint], sport: Sport = .ski, beats: [HeartReading] = [], recorded: Bool = false) async throws -> Saved {
        var live: AnyObject?, burned: Double?
        if recorded {
            going = false
            burned = WristLink.shared.finish()
            swap(&live, &running)
            if live == nil, isOn, #available(iOS 26, *) { live = await leftOver() }
        }
        // Whatever happens below, the workout must not be left running.
        defer { if #available(iOS 26, *) { (live as? LiveWorkout)?.discard() } }
        guard isOn, day.end > day.start, busy.insert(day.id).inserted else { return .nothing }
        defer { busy.remove(day.id) }
        // Apple Health takes nothing while the phone is locked, and doesn't always say so. A day that doesn't make it is tried again later.
        if recorded { owed.insert(day.id.uuidString) }
        await unlocked()
        let result = try await add(day, track: track, sport: sport, beats: beats, burned: burned, live: &live)
        if result != .nothing { owed.remove(day.id.uuidString) }
        return result
    }

    /// Days that still have to go to Apple Health.
    private(set) var owed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "owedToHealth") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "owedToHealth") }
    }

    private func unlocked() async {
        guard !UIApplication.shared.isProtectedDataAvailable else { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map({ _ in () }) { return }
    }

    private func add(_ day: SkiDay, track: [TrackPoint], sport: Sport, beats: [HeartReading], burned: Double?, live: inout AnyObject?) async throws -> Saved {
        if let old = try await workout(of: day.id) {
            // Saved as the phone was being locked, which leaves the route behind.
            if old.sourceRevision.source == .default(), mayWrite(HKSeriesType.workoutRoute()), await !hasRoute(old) { try await store.save(route: track, for: old) }
            return .already
        }
        // Two apps recording side by side would otherwise count the day, and its energy, twice.
        if let name = await otherApp(for: day) { return .by(name) }
        let start = Date(timeIntervalSince1970: day.start), end = Date(timeIntervalSince1970: day.end)

        var saved: HKWorkout?
        // One that began late, or that another app's workout put an end to, doesn't tell the whole day.
        if #available(iOS 26, *), let l = live as? LiveWorkout, [.running, .paused].contains(l.session.state), abs(l.started.timeIntervalSince(start)) < 900, l.started < end {
            l.session.stopActivity(with: end)
            try? await fill(l.builder, day, beats: l.hasHeart ? [] : beats, energy: l.hasEnergy ? nil : Rider.shared.weight.map(day.energy))
            if (try? await l.builder.endCollection(at: end)) != nil {
                do {
                    saved = try await l.builder.finishWorkout()
                    l.session.end()
                    live = nil
                    // Saved, but the phone was just locked and won't show it. The route goes in next time.
                    if saved == nil { return .nothing }
                } catch {}
            }
        }
        if saved == nil {
            let builder = HKWorkoutBuilder(healthStore: store, configuration: Self.kind(sport), device: .local())
            try await builder.beginCollection(at: start)
            // What the watch sent is worth adding even though its own readings are in Apple Health too: only then do they belong to this workout.
            let known = beats.isEmpty ? true : burned != nil ? false : await !heartRate(from: start, to: end).isEmpty
            try await fill(builder, day, beats: known ? [] : beats, energy: burned ?? Rider.shared.weight.map(day.energy))
            try await builder.endCollection(at: end)
            saved = try await builder.finishWorkout()
        }
        guard let saved else { return .nothing }
        if mayWrite(HKSeriesType.workoutRoute()) { try await store.save(route: track, for: saved) }
        return .added
    }

    /// Everything iOS didn't collect by itself.
    private func fill(_ builder: HKWorkoutBuilder, _ day: SkiDay, beats: [HeartReading], energy: Double?) async throws {
        var samples: [HKSample] = []
        let runs = day.runs.filter { $0.segment.distance > 0 && $0.segment.end > $0.segment.start }.map(\.segment)
        func span(_ s: Segment) -> (Date, Date) { (Date(timeIntervalSince1970: s.start), Date(timeIntervalSince1970: s.end)) }
        let meters = HKQuantityType(.distanceDownhillSnowSports)
        if mayWrite(meters) { samples += runs.map { HKQuantitySample(type: meters, quantity: HKQuantity(unit: .meter(), doubleValue: $0.distance), start: span($0).0, end: span($0).1) } }
        // Spread over the runs by how long each took.
        let burned = HKQuantityType(.activeEnergyBurned), moving = runs.reduce(0) { $0 + $1.movingTime }
        if let energy, moving > 0, mayWrite(burned) {
            samples += runs.filter { $0.movingTime > 0 }.map { HKQuantitySample(type: burned, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: energy * $0.movingTime / moving), start: span($0).0, end: span($0).1) }
        }
        let heart = HKQuantityType(.heartRate)
        if mayWrite(heart) {
            // A strap reports every second. Every five is what a watch keeps, and plenty for a graph.
            var last = 0.0
            for b in beats where b.time - last >= 5 && b.time >= day.start && b.time <= day.end {
                last = b.time
                let at = Date(timeIntervalSince1970: b.time)
                samples.append(HKQuantitySample(type: heart, quantity: HKQuantity(unit: .beats, doubleValue: b.rate), start: at, end: at))
            }
        }
        if !samples.isEmpty { try await builder.addSamples(samples) }
        try await builder.addMetadata([
            HKMetadataKeyExternalUUID: day.id.uuidString,
            HKMetadataKeyWorkoutBrandName: day.resort,
            HKMetadataKeyElevationDescended: HKQuantity(unit: .meter(), doubleValue: day.vertical),
            HKMetadataKeyMaximumSpeed: HKQuantity(unit: .meter().unitDivided(by: .second()), doubleValue: day.topSpeed),
        ])
    }

    #if DEBUG
    /// What Apple Health holds, in words, for checking from outside.
    func report() async -> String {
        let look = HKSampleQueryDescriptor(predicates: [.workout()], sortDescriptors: [SortDescriptor(\.startDate)])
        var out = "on \(isOn), age \(Rider.shared.age ?? -1), weight \(Rider.shared.weight ?? -1)\n"
        for w in (try? await look.result(for: store)) ?? [] {
            func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double { w.statistics(for: HKQuantityType(id))?.sumQuantity()?.doubleValue(for: unit) ?? 0 }
            let route = try? await HKSampleQueryDescriptor(predicates: [.sample(type: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: w))], sortDescriptors: []).result(for: store)
            let beats = w.statistics(for: HKQuantityType(.heartRate))
            out += "\(w.startDate) – \(w.endDate) type \(w.workoutActivityType.rawValue) moving \(Int(w.duration))s events \(w.workoutEvents?.count ?? 0) "
            out += "distance \(Int(sum(.distanceDownhillSnowSports, .meter())))m energy \(Int(sum(.activeEnergyBurned, .kilocalorie())))kcal "
            out += "heart \(Int(beats?.averageQuantity()?.doubleValue(for: .beats) ?? 0))/\(Int(beats?.maximumQuantity()?.doubleValue(for: .beats) ?? 0)) "
            out += "route points \(route?.reduce(0) { $0 + (($1 as? HKSeriesSample)?.count ?? 0) } ?? 0) from \(w.sourceRevision.source.name) \(w.metadata?.keys.sorted() ?? [])\n"
        }
        return out + "live \(running == nil ? "no" : "yes")\n"
    }
    #endif

    // MARK: Reading

    /// Heart rate from any watch, strap or AirPods that write to Apple Health.
    func heartRate(from start: Date, to end: Date) async -> [HeartReading] {
        guard isOn else { return [] }
        let look = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: HKQuery.predicateForSamples(withStart: start, end: end))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        return ((try? await look.result(for: store)) ?? []).map {
            HeartReading(time: $0.startDate.timeIntervalSince1970, rate: $0.quantity.doubleValue(for: .beats))
        }
    }

    /// Kilocalories in the day's own workout.
    func energy(of day: SkiDay) async -> Double? {
        guard isOn else { return nil }
        let sum = (try? await workout(of: day.id))??.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        return sum.flatMap { $0 >= 1 ? $0 : nil }
    }

    private func workout(of id: UUID) async throws -> HKWorkout? {
        let look = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [id.uuidString]))],
            sortDescriptors: [], limit: 1)
        return try await look.result(for: store).first
    }

    private func hasRoute(_ w: HKWorkout) async -> Bool {
        let look = HKSampleQueryDescriptor(predicates: [.sample(type: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: w))], sortDescriptors: [], limit: 1)
        return await !((try? look.result(for: store)) ?? []).isEmpty
    }

    /// The name of another app that already saved most of this day, such as Slopes.
    private func otherApp(for day: SkiDay) async -> String? {
        let start = Date(timeIntervalSince1970: day.start), end = Date(timeIntervalSince1970: day.end)
        let look = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: end))], sortDescriptors: [])
        return ((try? await look.result(for: store)) ?? []).first { w in
            let shared = min(w.endDate, end).timeIntervalSince(max(w.startDate, start))
            return w.sourceRevision.source != .default() && [.downhillSkiing, .snowboarding, .snowSports, .crossCountrySkiing].contains(w.workoutActivityType) && shared > (day.end - day.start) / 2
        }?.sourceRevision.source.name
    }
}

@available(iOS 26, *) private final class LiveWorkout: NSObject, HKLiveWorkoutBuilderDelegate {
    let session: HKWorkoutSession
    let builder: HKLiveWorkoutBuilder
    var started: Date { session.startDate ?? .distantPast }
    var hasHeart: Bool { builder.statistics(for: HKQuantityType(.heartRate)) != nil }
    var hasEnergy: Bool { (builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()) ?? 0) >= 1 }

    init(_ session: HKWorkoutSession, _ kind: HKWorkoutConfiguration, _ store: HKHealthStore) {
        self.session = session
        builder = session.associatedWorkoutBuilder()
        super.init()
        let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: kind)
        // The runs' own distance goes in at the end. This one would count the lifts too.
        source.disableCollection(for: HKQuantityType(.distanceDownhillSnowSports))
        builder.dataSource = source
        builder.delegate = self
    }

    func discard() {
        session.end()
        builder.discardWorkout()
    }

    func workoutBuilder(_ builder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let kind = HKQuantityType(.heartRate)
        guard types.contains(kind), let seen = builder.statistics(for: kind), let latest = seen.mostRecentQuantity() else { return }
        let reading = HeartReading(time: (seen.mostRecentQuantityDateInterval()?.end ?? .now).timeIntervalSince1970, rate: latest.doubleValue(for: .beats))
        Task { @MainActor in Pulse.shared.add(reading, from: .health) }
    }

    func workoutBuilderDidCollectEvent(_ builder: HKLiveWorkoutBuilder) {}
}

/// The switch for a settings screen. Turning it on is what asks for permission.
struct HealthToggle: View {
    @State private var refused = false

    var body: some View {
        if Health.available {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Save days to Apple Health", isOn: Binding(get: { Health.shared.isOn }, set: { on in
                    guard on else { Health.shared.turnOff(); return }
                    Task {
                        try? await Health.shared.turnOn()
                        refused = !Health.shared.isOn
                    }
                }))
                .font(.headline)
                Text(refused ? "Apple Health didn’t allow it. Open the Health app, tap your picture, then Apps and Corduroy."
                             : "Each day is saved as a workout with its route, distance and energy. If another ski app already saved the same day, it isn’t added twice.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
