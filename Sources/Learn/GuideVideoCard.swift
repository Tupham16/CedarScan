import AVKit
import SwiftUI

/// `GET guide-video` (F12, server `lib/guide-video.ts`, public: the first-run guide opens before
/// most people sign in). nil url = no film yet: the card is not drawn at all.
struct GuideVideoResponse: Decodable {
    let guideVideoUrl: String?
    let guideVideoPosterUrl: String?
    let guideVideoSeconds: Int?
}

/// The film's address, asked once per launch (again after a failure) by the screens that show the
/// card. In memory only: an old URL kept on the phone could outlive the film on the server.
@MainActor
final class GuideVideo: ObservableObject {
    static let shared = GuideVideo()
    @Published private(set) var film: URL?
    @Published private(set) var poster: URL?
    @Published private(set) var seconds: Int?
    private var loaded = false
    private var loading = false

    func load() async {
        guard !loaded, !loading else { return }
        loading = true
        defer { loading = false }
        guard let response: GuideVideoResponse = try? await APIClient.shared.guideVideo() else { return }
        loaded = true
        film = httpsURL(response.guideVideoUrl)
        poster = film == nil ? nil : httpsURL(response.guideVideoPosterUrl)
        seconds = film == nil ? nil : response.guideVideoSeconds.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// Mockup 85: poster + play button + length, title and one line under it. Draws NOTHING while the
/// server has no film (no gap, no poster request). Tap = the system full-screen player, streamed.
struct GuideVideoCard: View {
    @ObservedObject private var video = GuideVideo.shared

    var body: some View {
        if let film = video.film {
            Button {
                GuidePlayer.play(film)
            } label: {
                card
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.startsMediaSession)
            .accessibilityValue(video.seconds.map { Duration.seconds($0).formatted(.units(allowed: [.minutes, .seconds], width: .wide)) } ?? "")
        }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            posterArea
            VStack(alignment: .leading, spacing: 2) {
                WrappedText(String(localized: "Watch: how to scan a home"), style: .headline, weight: .semibold)
                WrappedText(String(localized: "Same tips as the guide below."), style: .subheadline, color: .secondaryLabel)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(shape.fill(Theme.card))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        .contentShape(shape)
    }

    private var posterArea: some View {
        // Dark fill = the look while the poster loads, fails or was never set.
        LinearGradient(colors: [Color(white: 0.24), Color(white: 0.13)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let poster = video.poster {
                    AsyncImage(url: poster) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                    .accessibilityHidden(true)
                }
            }
            .clipped()
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(.white.opacity(0.92)))
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomTrailing) {
                if let seconds = video.seconds {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.7)))
                        .padding(10)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// The system player (its own Done button, scrubbing, AirPlay), presented by UIKit on top of
/// whatever shows — the Learn tab or the first-run guide sheet. ✗ a SwiftUI cover here: nothing in
/// SwiftUI has to track it. ✗ a subclass: Apple does not support subclassing AVPlayerViewController.
@MainActor
enum GuidePlayer {
    static func play(_ url: URL) {
        // A second tap while the first player is coming up: that player is already the top.
        guard let top = PaymentFlow.topViewController(), !(top is AVPlayerViewController) else { return }
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(url: url)
        controller.allowsPictureInPicturePlayback = false
        // Over, ✗ `.fullScreen`: the screen underneath stays in the window (no SwiftUI safe-area
        // reload when it comes back; the player is opaque anyway).
        controller.modalPresentationStyle = .overFullScreen
        // Lives exactly as long as the player screen (released with it after Done / swipe down).
        objc_setAssociatedObject(controller, &PlaybackAudio.key, PlaybackAudio(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        top.present(controller, animated: true) { controller.player?.play() }
    }
}

/// Sound plays with the silent switch on while the film is open (narration; captions are burned in
/// too); the earlier audio setup comes back when the player screen goes away, so the scan coach's
/// voice keeps its own rules.
private final class PlaybackAudio {
    static var key: UInt8 = 0
    private let category: AVAudioSession.Category
    private let mode: AVAudioSession.Mode
    private let options: AVAudioSession.CategoryOptions

    init() {
        let session = AVAudioSession.sharedInstance()
        category = session.category
        mode = session.mode
        options = session.categoryOptions
        try? session.setCategory(.playback, mode: .moviePlayback)
    }

    deinit {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(category, mode: mode, options: options)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}
