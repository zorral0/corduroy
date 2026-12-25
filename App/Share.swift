import CoreLocation
import Photos
import SkiCore
import SwiftUI

/// A few pictures of the day to send, swiped between, with what you can do with the one in front.
struct ShareDay: View {
    enum Style: Int, CaseIterable, Identifiable { case snow, night, clear, versus; var id: Int { rawValue } }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let day: SkiDay
    let track: [TrackPoint]
    /// The friend who was there, for the card with both of you on it.
    @State private var rival: (name: String, day: SkiDay)?
    @State private var style: Style? = .snow
    @State private var pictures: [Style: UIImage] = [:]
    @State private var done: String?
    @State private var refused = false

    var body: some View {
        let picture = pictures[style ?? .snow]
        VStack(spacing: 18) {
            SheetHeader(title: "Share", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }.padding(.horizontal, 16).padding(.top, 18)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(Style.allCases.filter { $0 != .versus || rival != nil }) { s in
                        ZStack {
                            if s == .clear { Checks() }
                            if let p = pictures[s] { Image(uiImage: p).resizable().scaledToFit() } else { ProgressView() }
                        }
                        .aspectRatio(0.8, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 22)).shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                        .containerRelativeFrame(.horizontal) { w, _ in w }
                        .scrollTransition { v, phase in v.scaleEffect(phase.isIdentity ? 1 : 0.92).opacity(phase.isIdentity ? 1 : 0.6) }
                        .accessibilityLabel(s == .clear ? "Your lines on a clear background" : s == .versus ? "You and \(rival?.name ?? "a friend")" : s == .night ? "Dark picture of the day" : "Light picture of the day")
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 36, for: .scrollContent).scrollClipDisabled().scrollTargetBehavior(.viewAligned).scrollPosition(id: $style).scrollIndicators(.hidden)
            Text(done ?? (style == .clear ? "Clear background, to lay over a photo" : " ")).font(.subheadline).foregroundStyle(.secondary).contentTransition(.opacity)
            HStack(spacing: 28) {
                act("Save", "square.and.arrow.down") { await save() }
                act("Copy", "doc.on.doc") {
                    if let data = picture?.pngData() { UIPasteboard.general.setData(data, forPasteboardType: "public.png"); say("Copied") }
                }
                if let picture {
                    let shared = SharedPicture(name: day.resort) { picture.pngData() ?? Data() }
                    ShareLink(item: shared, preview: SharePreview(day.resort, image: Image(uiImage: picture))) { face("Share", "square.and.arrow.up") }.buttonStyle(Press())
                }
            }
            .disabled(picture == nil)
            Spacer(minLength: 0)
        }
        .background(Color.page).presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: style).sensoryFeedback(.success, trigger: done) { $1 != nil }
        .alert("Couldn’t Save", isPresented: $refused) {} message: { Text("Allow Corduroy to add photos in Settings, under Privacy and Security, then Photos.") }
        .task {
            rival = model.friends.alongside(day, place: model.store.place).first
            for s in Style.allCases {
                if s == .versus { if let rival { pictures[s] = SharePicture.image(VersusPicture(day: day, name: rival.name, other: rival.day)) } }
                else { pictures[s] = SharePicture.image(DayPicture(day: day, track: track, style: s)) }
                await Task.yield()
            }
        }
    }

    private func act(_ name: String, _ symbol: String, _ work: @escaping () async -> Void) -> some View {
        Button { Task { await work() } } label: { face(name, symbol) }.buttonStyle(Press())
    }

    private func face(_ name: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Color(0xFFFFFF, 0x0B1117)).frame(width: 58, height: 58).background(Color.accentColor, in: .circle)
            Text(name).font(.footnote.weight(.semibold)).foregroundStyle(Color.primary)
        }
    }

    private func say(_ s: String) { withAnimation { done = s }; Task { try? await Task.sleep(for: .seconds(2)); withAnimation { done = nil } } }

    private func save() async {
        guard let data = pictures[style ?? .snow]?.pngData() else { return }
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { refused = true; return }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
            say("Saved to Photos")
        } catch { refused = true }
    }

    /// The usual gray squares that stand for see-through.
    private struct Checks: View {
        var body: some View {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.62)))
                let s: CGFloat = 12
                for y in 0...Int(size.height / s) { for x in 0...Int(size.width / s) where (x + y) % 2 == 0 {
                    context.fill(Path(CGRect(x: CGFloat(x) * s, y: CGFloat(y) * s, width: s, height: s)), with: .color(Color(white: 0.52)))
                } }
            }
        }
    }
}

/// A picture that's only drawn once someone really sends it.
struct SharedPicture: Transferable {
    let name: String
    let draw: @MainActor @Sendable () -> Data
    static var transferRepresentation: some TransferRepresentation { DataRepresentation(exportedContentType: .png) { await $0.draw() }.suggestedFileName { $0.name + ".png" } }
}

/// The photos taken while you were out, on the day and at their spots on the mountain.
struct DayPhotos: View {
    let open: OpenDay
    @State private var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var shots: [PHAsset] = []
    @State private var large: Shot?

    private struct Shot: Identifiable { var asset: PHAsset; var id: String { asset.localIdentifier } }

    var body: some View {
        Group {
            switch access {
            case .notDetermined:
                Button {
                    Task { access = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "photo.on.rectangle.angled").font(.title3).foregroundStyle(Color.accentColor).frame(width: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add photos from this day").font(.headline)
                            Text("They show up here and where you took them. They stay on your phone.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .cardBox(14)
                }
                .buttonStyle(CardButton())
            case .authorized, .limited:
                if !shots.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Photos").font(.title3.weight(.heavy))
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 8) {
                                ForEach(shots, id: \.localIdentifier) { a in
                                    Button { large = Shot(asset: a) } label: { PhotoView(asset: a, side: 116).frame(width: 116, height: 116).clipShape(.rect(cornerRadius: 16)) }.buttonStyle(Press())
                                        .accessibilityLabel(a.creationDate.map { "Photo at \(Show.time($0.timeIntervalSince1970, open.day.timeZone))" } ?? "Photo")
                                }
                            }
                        }
                        .frame(height: 116).scrollIndicators(.hidden).scrollClipDisabled()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            default: EmptyView()
            }
        }
        .task(id: access) { find() }
        .fullScreenCover(item: $large) { shot in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                PhotoView(asset: shot.asset, side: 1600, fills: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                Button("Close", systemImage: "xmark") { large = nil }.buttonStyle(RoundStyle()).padding(16)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func find() {
        guard access == .authorized || access == .limited else { return }
        let how = PHFetchOptions()
        how.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", Date(timeIntervalSince1970: open.day.start - 600) as NSDate, Date(timeIntervalSince1970: open.day.end + 600) as NSDate)
        how.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var all: [PHAsset] = []
        PHAsset.fetchAssets(with: .image, options: how).enumerateObjects { a, _, _ in all.append(a) }
        // Screenshots aren't pictures of the day.
        shots = all.filter { !$0.mediaSubtypes.contains(.photoScreenshot) }
        // One without a place was still taken at a moment, and the track knows where you were then.
        open.photos = shots.compactMap { a in
            if let c = a.location?.coordinate { return Coordinate(c.latitude, c.longitude) }
            guard let t = a.creationDate?.timeIntervalSince1970, let p = open.track.at(t), abs(p.time - t) < 120 else { return nil }
            return Coordinate(p.latitude, p.longitude)
        }
    }
}

private struct PhotoView: View {
    let asset: PHAsset
    let side: CGFloat
    var fills = true
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if fills { Color.well }
            if let image { if fills { Image(uiImage: image).resizable().scaledToFill() } else { Image(uiImage: image).resizable().scaledToFit() } }
        }
        .task {
            let how = PHImageRequestOptions()
            how.deliveryMode = .opportunistic
            how.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side * 3, height: side * 3), contentMode: fills ? .aspectFill : .aspectFit, options: how) { found, _ in
                guard let found else { return }
                MainActor.assumeIsolated { image = found }
            }
        }
    }
}
