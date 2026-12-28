import AVFoundation
import SwiftUI
import UIKit

/// Hardware-accelerated `AVPlayerLayer` host view for smooth 60–120 fps native `.mp4` playback.
private struct CharmAVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// 100% Native iOS Photos-style Video Player with Liquid Glass floating capsule scrubber.
/// Plays local `.mp4` files directly from iPhone flash via hardware H.264 decode (zero HTTP overhead,
/// frame-accurate zero-tolerance scrubbing, reliable Back button + swipe-down-to-dismiss).
struct NativeVideoPlayerView: View {
    let videoURL: URL
    let title: String
    let subtitle: String
    let loop: Bool
    var onDismiss: () -> Void

    @State private var player: AVPlayer
    @State private var isPlaying: Bool = true
    @State private var isMuted: Bool = false
    @State private var currentTime: Double = 0.0
    @State private var duration: Double = 1.0
    @State private var isScrubbing: Bool = false
    @State private var isSeekInProgress: Bool = false
    @State private var chaseTime: Double? = nil
    @State private var resumeAfterSeek: Bool = false
    @State private var showChrome: Bool = true
    @State private var dragDismissOffset: CGFloat = 0.0
    @State private var timeObserver: Any? = nil
    @State private var endObserver: NSObjectProtocol? = nil
    @State private var durationTask: Task<Void, Never>? = nil
    @State private var showShareSheet: Bool = false

    init(videoURL: URL, title: String = "Video", subtitle: String = "", loop: Bool = false, onDismiss: @escaping () -> Void) {
        self.videoURL = videoURL
        self.title = title
        self.subtitle = subtitle
        self.loop = loop
        self.onDismiss = onDismiss
        let p = AVPlayer(url: videoURL)
        p.actionAtItemEnd = loop ? .none : .pause
        self._player = State(initialValue: p)
    }

    private func closePlayer() {
        CharmHaptics.shared.light()
        player.pause()
        onDismiss()
    }

    var body: some View {
        let dismissProgress = min(1.0, max(0.0, Double(dragDismissOffset) / 240.0))

        VStack(spacing: 0) {
            // Top Apple Photos Liquid Glass Bar (always well below Dynamic Island!)
            if showChrome {
                CharmGlassContainer(spacing: 12) {
                    HStack {
                        Button {
                            closePlayer()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .contentShape(Circle())
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        Spacer()

                        VStack(spacing: 1) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .charmCapsuleGlass()

                        Spacer()

                        Button {
                            CharmHaptics.shared.light()
                            showShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .contentShape(Circle())
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .transition(.opacity)
            }

            // Middle Video Tap & Swipe-Down-to-Dismiss Area (never steals taps from top/bottom buttons!)
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showChrome.toggle()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 20)
                        .onChanged { val in
                            if val.translation.height > 8 && abs(val.translation.height) > abs(val.translation.width) {
                                dragDismissOffset = val.translation.height
                            }
                        }
                        .onEnded { val in
                            if val.translation.height > 110 || val.predictedEndTranslation.height > 220 {
                                closePlayer()
                            } else {
                                withAnimation(.spring(duration: 0.3, bounce: 0.22)) {
                                    dragDismissOffset = 0
                                }
                            }
                        }
                )

            // Bottom iOS Photos Floating Liquid Glass Scrubber Capsule
            if showChrome {
                VStack(spacing: 8) {
                    HStack {
                        Text(formatClock(currentTime))
                        Spacer()
                        Text("-\(formatClock(max(0, duration - currentTime)))")
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .padding(.horizontal, 26)
                    .opacity(isScrubbing ? 1.0 : 0.72)

                    HStack(spacing: 12) {
                        Button {
                            CharmHaptics.shared.light()
                            togglePlayback()
                        } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        CharmGlassSlider(
                            value: Binding(
                                get: { currentTime },
                                set: { next in
                                    currentTime = next
                                    requestCoalescedSeek(to: next)
                                }
                            ),
                            range: 0...max(0.2, duration),
                            tint: .white,
                            trackBackground: .white.opacity(0.26),
                            onEditingChanged: { dragging in
                                isScrubbing = dragging
                                if dragging {
                                    resumeAfterSeek = isPlaying
                                    player.pause()
                                } else if resumeAfterSeek {
                                    if !isSeekInProgress {
                                        player.play()
                                    }
                                }
                            }
                        )

                        Button {
                            CharmHaptics.shared.light()
                            isMuted.toggle()
                            player.isMuted = isMuted
                        } label: {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(isMuted ? .white.opacity(0.55) : .white)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 56)
                    .charmCapsuleGlass()
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 22)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color.black
                CharmAVPlayerLayerView(player: player)
            }
            .ignoresSafeArea()
        }
        .clipShape(RoundedRectangle(cornerRadius: CGFloat(dismissProgress) * 38, style: .continuous))
        .scaleEffect(1.0 - CGFloat(dismissProgress) * 0.08)
        .offset(y: max(0, dragDismissOffset))
        .preferredColorScheme(.dark)
        .onAppear { setupPlayer() }
        .onDisappear { teardownPlayer() }
        .sheet(isPresented: $showShareSheet) {
            NativeShareSheet(items: [videoURL])
        }
    }

    private func requestCoalescedSeek(to target: Double) {
        chaseTime = target
        guard !isSeekInProgress else { return }
        drainCoalescedSeek()
    }

    private func drainCoalescedSeek() {
        guard let target = chaseTime else {
            isSeekInProgress = false
            if !isScrubbing && resumeAfterSeek && isPlaying {
                player.play()
            }
            return
        }
        chaseTime = nil
        isSeekInProgress = true
        let cm = CMTime(seconds: max(0, target), preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                drainCoalescedSeek()
            }
        }
    }

    private func setupPlayer() {
        teardownPlayer()
        let sess = AVAudioSession.sharedInstance()
        try? sess.setCategory(.playback, mode: .moviePlayback, options: [])
        try? sess.setActive(true)

        durationTask = Task {
            if let asset = player.currentItem?.asset,
               let cmDur = try? await asset.load(.duration),
               !Task.isCancelled {
                let sec = CMTimeGetSeconds(cmDur)
                if sec.isFinite && sec > 0.1 {
                    await MainActor.run { self.duration = sec }
                }
            }
        }

        let interval = CMTime(seconds: 0.04, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { cm in
            MainActor.assumeIsolated {
                guard !isScrubbing && !isSeekInProgress else { return }
                let s = CMTimeGetSeconds(cm)
                if s.isFinite && s >= 0 {
                    currentTime = s
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if loop {
                    player.seek(to: .zero)
                    player.play()
                } else {
                    isPlaying = false
                }
            }
        }

        player.play()
        isPlaying = true
    }

    private func teardownPlayer() {
        durationTask?.cancel()
        durationTask = nil
        chaseTime = nil
        isSeekInProgress = false
        player.pause()
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
    }

    private func togglePlayback() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0.2 && currentTime >= duration - 0.12 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play()
            isPlaying = true
        }
    }

    private func formatClock(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Reusable UIKit Share Sheet wrapper for SwiftUI.
struct NativeShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
