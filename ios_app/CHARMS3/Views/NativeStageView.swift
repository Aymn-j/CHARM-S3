import QuartzCore
import SwiftUI
import UIKit

enum NativeStageTheme: String, CaseIterable, Identifiable {
    case appleAmbient
    case vinylSpin
    case paperEditorial
    case auroraSilk
    case chromeY2K
    case neonTokyo
    case starfield
    case sakuraDrift
    case goldenHour
    case waveformRiver
    case obsidianMinimal
    case quranNoor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleAmbient: return "Ambient"
        case .vinylSpin: return "Vinyl Spin"
        case .paperEditorial: return "Paper"
        case .auroraSilk: return "Aurora Silk"
        case .chromeY2K: return "Chrome Y2K"
        case .neonTokyo: return "Neon Tokyo"
        case .starfield: return "Starfield"
        case .sakuraDrift: return "Sakura"
        case .goldenHour: return "Golden Hour"
        case .waveformRiver: return "Sound Wave"
        case .obsidianMinimal: return "Obsidian"
        case .quranNoor: return "Noor"
        }
    }

    var isLightSurface: Bool {
        self == .paperEditorial
    }

    var previewColors: [Color] {
        switch self {
        case .appleAmbient: return [Color(red: 0.25, green: 0.36, blue: 0.72), Color(red: 0.48, green: 0.18, blue: 0.48)]
        case .vinylSpin: return [Color(red: 0.26, green: 0.16, blue: 0.10), Color(red: 0.08, green: 0.06, blue: 0.06)]
        case .paperEditorial: return [Color(red: 0.96, green: 0.94, blue: 0.89), Color(red: 0.88, green: 0.84, blue: 0.77)]
        case .auroraSilk: return [Color(red: 0.08, green: 0.56, blue: 0.54), Color(red: 0.28, green: 0.14, blue: 0.54)]
        case .chromeY2K: return [Color(red: 0.22, green: 0.24, blue: 0.34), Color(red: 0.09, green: 0.09, blue: 0.15)]
        case .neonTokyo: return [Color(red: 0.56, green: 0.10, blue: 0.44), Color(red: 0.08, green: 0.14, blue: 0.34)]
        case .starfield: return [Color(red: 0.04, green: 0.07, blue: 0.18), Color(red: 0.01, green: 0.02, blue: 0.05)]
        case .sakuraDrift: return [Color(red: 0.46, green: 0.20, blue: 0.34), Color(red: 0.16, green: 0.09, blue: 0.20)]
        case .goldenHour: return [Color(red: 0.76, green: 0.34, blue: 0.16), Color(red: 0.22, green: 0.10, blue: 0.14)]
        case .waveformRiver: return [Color(red: 0.10, green: 0.34, blue: 0.66), Color(red: 0.04, green: 0.08, blue: 0.18)]
        case .obsidianMinimal: return [Color(red: 0.07, green: 0.07, blue: 0.09), Color.black]
        case .quranNoor: return [Color(red: 0.07, green: 0.30, blue: 0.24), Color(red: 0.03, green: 0.10, blue: 0.09)]
        }
    }

    var accentColor: Color {
        switch self {
        case .paperEditorial: return Color(red: 0.12, green: 0.11, blue: 0.10)
        case .goldenHour: return Color(red: 1.0, green: 0.78, blue: 0.40)
        case .sakuraDrift: return Color(red: 1.0, green: 0.72, blue: 0.84)
        case .neonTokyo: return Color(red: 1.0, green: 0.36, blue: 0.76)
        case .auroraSilk: return Color(red: 0.36, green: 0.94, blue: 0.82)
        case .quranNoor: return Color(red: 0.90, green: 0.76, blue: 0.42)
        case .chromeY2K: return Color(red: 0.78, green: 0.84, blue: 1.0)
        default: return .white
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .paperEditorial, .goldenHour, .quranNoor: return .serif
        case .chromeY2K, .neonTokyo, .starfield: return .rounded
        default: return .default
        }
    }
}

private enum StageDisplayMode: String, CaseIterable {
    case lyricsList
    case spotlight
    case artwork
}

/// 100% Native iOS 26 Apple Music-Grade Now Playing & Synced Lyrics Stage.
/// Powered by 120 Hz `TimelineView` + SwiftUI GPU `Canvas`, tap-any-lyric-to-seek,
/// swipe-down-to-dismiss sheet physics, dynamic cover-art color extraction, and 12 live themes.
struct NativeStageView: View {
    @ObservedObject var store: CharmNativeStore
    var initialTrackId: String? = nil
    var preferredSkin: String? = nil
    var onDismiss: () -> Void

    @AppStorage("charm_native_stage_theme") private var savedThemeRaw: String = NativeStageTheme.appleAmbient.rawValue
    @State private var theme: NativeStageTheme = .appleAmbient
    @State private var displayMode: StageDisplayMode = .lyricsList
    @State private var showThemePicker: Bool = false
    @State private var focusHideChrome: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubDraftTime: Double = 0.0
    @State private var userScrollPausedUntil: CFTimeInterval = 0.0
    @State private var scrollToLiveNonce: Int = 0
    @State private var dragDismissOffset: CGFloat = 0.0
    @State private var pollTask: Task<Void, Never>? = nil

    private var primaryFG: Color {
        theme.isLightSurface ? Color(red: 0.11, green: 0.10, blue: 0.09) : .white
    }

    private var secondaryFG: Color {
        theme.isLightSurface ? Color(red: 0.11, green: 0.10, blue: 0.09).opacity(0.60) : .white.opacity(0.66)
    }

    private var activeEnergy: Double {
        guard store.spkPlaying && !store.spkPaused else { return 0.12 }
        let sum = store.spkBars.reduce(0, +)
        return min(1.0, max(0.15, Double(sum) / Double(max(1, store.spkBars.count) * 70)))
    }

    var body: some View {
        let dismissProgress = min(1.0, max(0.0, Double(dragDismissOffset) / 260.0))
        let isPlaying = store.spkPlaying && !store.spkPaused
        let isStaticTheme = (theme == .obsidianMinimal || theme == .paperEditorial)
        let pauseTimeline = !isPlaying && (isStaticTheme || !store.spkLoaded)

        TimelineView(.animation(minimumInterval: isPlaying ? (1.0 / 60.0) : (1.0 / 18.0), paused: pauseTimeline)) { timeline in
            let nowTime = CACurrentMediaTime()
            let animT = timeline.date.timeIntervalSinceReferenceDate
            let livePos = isScrubbing ? scrubDraftTime : store.interpolatedPlaybackTime(at: nowTime)
            let activeIdx = activeLyricIndex(at: livePos + store.lyricsOffsetS)

            // Main Vertical Layout strictly constrained to screen width; theme canvas lives in .background!
            VStack(spacing: 0) {
                // Swipe-down grabber pill
                Capsule()
                    .fill(primaryFG.opacity(0.32))
                    .frame(width: 40, height: 5)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                // Top Track Bar (2 clean Liquid Glass buttons — zero clutter!)
                if !focusHideChrome {
                    topHeaderBar
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Centerpiece: Lyrics List / Kinetic Spotlight / Vinyl & Artwork Hero
                centerStageArea(livePos: livePos, activeIdx: activeIdx, animT: animT, nowTime: nowTime)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Bottom Transport & Volume Controls
                if !focusHideChrome {
                    bottomTransportDeck(livePos: livePos)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 22)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                StageThemeCanvas(
                    theme: theme,
                    time: animT,
                    isPlaying: store.spkPlaying && !store.spkPaused,
                    energy: activeEnergy,
                    palette: store.coverPalette,
                    coverImage: store.spkCoverImage
                )
                .ignoresSafeArea()
            }
            .animation(.spring(duration: 0.32, bounce: 0.2), value: focusHideChrome)
            .mask {
                RoundedRectangle(cornerRadius: dragDismissOffset > 2 ? CGFloat(dismissProgress) * 42 : 0, style: .continuous)
                    .ignoresSafeArea()
            }
            .scaleEffect(1.0 - CGFloat(dismissProgress) * 0.06)
            .offset(y: max(0, dragDismissOffset))
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { val in
                        // Only engage swipe-to-dismiss on predominantly downward pulls
                        if val.translation.height > 12 && abs(val.translation.height) > abs(val.translation.width) * 1.4 {
                            dragDismissOffset = val.translation.height
                        }
                    }
                    .onEnded { val in
                        if val.translation.height > 135 || val.predictedEndTranslation.height > 260 {
                            CharmHaptics.shared.light()
                            onDismiss()
                        } else {
                            withAnimation(.spring(duration: 0.34, bounce: 0.25)) {
                                dragDismissOffset = 0
                            }
                        }
                    }
            )
        }
        .preferredColorScheme(theme.isLightSurface ? .light : .dark)
        .charmToastOverlay(store.toastMessage)
        .onAppear {
            if preferredSkin == "quran_noor" {
                theme = .quranNoor
            } else if let saved = NativeStageTheme(rawValue: savedThemeRaw) {
                theme = saved
            }
            store.prepareTrackForStage(trackId: initialTrackId)
            if store.lyricsIsQuran && preferredSkin == "quran_noor" {
                theme = .quranNoor
            }
            startLightSyncLoop()
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
        .sheet(isPresented: $showThemePicker) {
            themePickerSheet
                .presentationDetents([.height(340), .medium])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Clean Top Header Bar
    private var topHeaderBar: some View {
        CharmGlassContainer(spacing: 10) {
            HStack(spacing: 12) {
                // Cover thumbnail
                ZStack {
                    if let cov = store.spkCoverImage {
                        Image(uiImage: cov)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipped()
                    } else {
                        LinearGradient(colors: theme.previewColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note")
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 8, y: 3)

                // Track Title + Artist (never shows "—")
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.spkTitle.isEmpty ? "Ready to Play" : store.spkTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(primaryFG)
                        .lineLimit(1)

                    let cleanArtist = store.spkArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanArtist.isEmpty && cleanArtist != "-" && cleanArtist != "—" {
                        Text(cleanArtist)
                            .font(.subheadline)
                            .foregroundStyle(secondaryFG)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                // Theme Button
                Button {
                    CharmHaptics.shared.light()
                    showThemePicker = true
                } label: {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(primaryFG)
                        .frame(width: 40, height: 40)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                // Clean Overflow Menu (Sync timing, View Style, Focus Mode, Close)
                Menu {
                    Picker("View", selection: $displayMode) {
                        Label("Scrolling Lyrics", systemImage: "text.alignleft").tag(StageDisplayMode.lyricsList)
                        Label("Spotlight Line", systemImage: "quote.opening").tag(StageDisplayMode.spotlight)
                        Label("Album Artwork", systemImage: "square.stack.fill").tag(StageDisplayMode.artwork)
                    }

                    Menu("Lyric Timing (\(String(format: "%+.1fs", store.lyricsOffsetS)))") {
                        Button("Earlier (-0.5s)") { store.nudgeLyricsOffset(delta: -0.5) }
                        Button("Earlier (-0.1s)") { store.nudgeLyricsOffset(delta: -0.1) }
                        Button("Later (+0.1s)") { store.nudgeLyricsOffset(delta: 0.1) }
                        Button("Later (+0.5s)") { store.nudgeLyricsOffset(delta: 0.5) }
                        Divider()
                        Button("Reset to 0.0s") { store.nudgeLyricsOffset(delta: -store.lyricsOffsetS) }
                    }

                    Button {
                        withAnimation(.spring(duration: 0.3)) { focusHideChrome = true }
                    } label: {
                        Label("Hide Controls", systemImage: "eye.slash")
                    }

                    Divider()

                    Button(role: .destructive) {
                        onDismiss()
                    } label: {
                        Label("Close Stage", systemImage: "xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(primaryFG)
                        .frame(width: 40, height: 40)
                        .charmCircleGlass(interactive: true)
                }
            }
        }
    }

    // MARK: - Center Stage Content
    @ViewBuilder
    private func centerStageArea(livePos: Double, activeIdx: Int, animT: Double, nowTime: CFTimeInterval) -> some View {
        let hasSynced = store.lyricsSynced && !store.lyricsLines.isEmpty
        if displayMode == .artwork || (!hasSynced && store.lyricsPlain.isEmpty && !store.lyricsLoading) {
            artworkHeroView(animT: animT)
                .onTapGesture {
                    if focusHideChrome { withAnimation(.spring(duration: 0.3)) { focusHideChrome = false } }
                }
        } else if displayMode == .spotlight && hasSynced {
            spotlightLyricsView(activeIdx: activeIdx)
                .onTapGesture {
                    withAnimation(.spring(duration: 0.3)) { focusHideChrome.toggle() }
                }
        } else if hasSynced {
            appleMusicLyricsList(activeIdx: activeIdx, nowTime: nowTime)
        } else if store.lyricsLoading {
            VStack(spacing: 12) {
                ProgressView().tint(primaryFG)
                Text("Loading lyrics…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(secondaryFG)
            }
        } else {
            ScrollView(showsIndicators: false) {
                Text(store.lyricsPlain)
                    .font(.system(size: 22, weight: .semibold, design: theme.fontDesign))
                    .foregroundStyle(primaryFG.opacity(0.88))
                    .lineSpacing(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 32)
            }
            .onTapGesture {
                if focusHideChrome { withAnimation(.spring(duration: 0.3)) { focusHideChrome = false } }
            }
        }
    }

    // MARK: - Apple Music Scrolling Synced Lyrics (Tap ANY Line to Seek!)
    private func appleMusicLyricsList(activeIdx: Int, nowTime: CFTimeInterval) -> some View {
        let isPausedByUser = nowTime < userScrollPausedUntil

        return ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: store.lyricsIsQuran ? .trailing : .leading, spacing: 26) {
                        Color.clear.frame(height: 54)

                        ForEach(store.lyricsLines) { line in
                            let isCurrent = line.id == activeIdx
                            let isPast = line.id < activeIdx

                            Button {
                                CharmHaptics.shared.selection()
                                userScrollPausedUntil = 0
                                Task { await store.seek(to: max(0, line.time - store.lyricsOffsetS)) }
                            } label: {
                                VStack(alignment: store.lyricsIsQuran ? .trailing : .leading, spacing: 6) {
                                    Text(line.text)
                                        .font(
                                            .system(
                                                size: store.lyricsIsQuran ? (isCurrent ? 31 : 25) : (isCurrent ? 30 : 25),
                                                weight: .bold,
                                                design: theme.fontDesign
                                            )
                                        )
                                        .italic(theme == .chromeY2K && isCurrent)
                                        .foregroundStyle(
                                            isCurrent
                                                ? (theme == .paperEditorial ? primaryFG : theme.accentColor)
                                                : primaryFG.opacity(isPast ? 0.28 : 0.44)
                                        )
                                        .multilineTextAlignment(store.lyricsIsQuran ? .trailing : .leading)
                                        .shadow(
                                            color: isCurrent && !theme.isLightSurface ? theme.accentColor.opacity(0.32) : .clear,
                                            radius: 14
                                        )

                                    if !line.translation.isEmpty {
                                        Text(line.translation)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(primaryFG.opacity(isCurrent ? 0.80 : 0.34))
                                            .multilineTextAlignment(store.lyricsIsQuran ? .trailing : .leading)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: store.lyricsIsQuran ? .trailing : .leading)
                                .scaleEffect(isCurrent ? 1.0 : 0.96, anchor: store.lyricsIsQuran ? .trailing : .leading)
                                .animation(.spring(duration: 0.42, bounce: 0.14), value: isCurrent)
                            }
                            .buttonStyle(.plain)
                            .id(line.id)
                        }

                        Color.clear.frame(height: 120)
                    }
                    .padding(.horizontal, 26)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.09),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { val in
                            if abs(val.translation.height) > 10 {
                                userScrollPausedUntil = CACurrentMediaTime() + 4.5
                            }
                        }
                )
                .onChange(of: activeIdx) { _, newIdx in
                    guard CACurrentMediaTime() >= userScrollPausedUntil else { return }
                    guard newIdx >= 0 && newIdx < store.lyricsLines.count else { return }
                    withAnimation(.spring(duration: 0.55, bounce: 0.08)) {
                        proxy.scrollTo(newIdx, anchor: UnitPoint(x: 0.5, y: 0.34))
                    }
                }
                .onChange(of: scrollToLiveNonce) { _, _ in
                    guard activeIdx >= 0 && activeIdx < store.lyricsLines.count else { return }
                    withAnimation(.spring(duration: 0.45, bounce: 0.12)) {
                        proxy.scrollTo(activeIdx, anchor: UnitPoint(x: 0.5, y: 0.34))
                    }
                }
                .onAppear {
                    if activeIdx >= 0 && activeIdx < store.lyricsLines.count {
                        proxy.scrollTo(activeIdx, anchor: UnitPoint(x: 0.5, y: 0.34))
                    }
                }
            }

            if isPausedByUser {
                Button {
                    CharmHaptics.shared.light()
                    userScrollPausedUntil = 0
                    scrollToLiveNonce &+= 1
                } label: {
                    Label("Back to Live", systemImage: "arrow.uturn.up")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(primaryFG)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .charmCapsuleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
                .padding(.bottom, 12)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .onTapGesture {
            if focusHideChrome {
                withAnimation(.spring(duration: 0.3)) { focusHideChrome = false }
            }
        }
    }

    // MARK: - Kinetic Spotlight Single-Line Mode
    private func spotlightLyricsView(activeIdx: Int) -> some View {
        let idx = max(0, min(store.lyricsLines.count - 1, activeIdx))
        let cur = store.lyricsLines[idx]
        let next = (idx + 1 < store.lyricsLines.count) ? store.lyricsLines[idx + 1] : nil

        return VStack(spacing: 20) {
            Text(cur.text)
                .font(.system(size: 36, weight: .heavy, design: theme.fontDesign))
                .italic(theme == .chromeY2K)
                .foregroundStyle(theme.isLightSurface ? primaryFG : theme.accentColor)
                .multilineTextAlignment(.center)
                .shadow(color: theme.isLightSurface ? .clear : theme.accentColor.opacity(0.35), radius: 18)
                .id("spot_\(cur.id)")
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))

            if !cur.translation.isEmpty {
                Text(cur.translation)
                    .font(.body.weight(.medium))
                    .foregroundStyle(secondaryFG)
                    .multilineTextAlignment(.center)
            }

            if let next {
                Text(next.text)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(primaryFG.opacity(0.36))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 28)
        .animation(.spring(duration: 0.48, bounce: 0.14), value: cur.id)
    }

    // MARK: - Apple Music Artwork / Vinyl Hero
    private func artworkHeroView(animT: Double) -> some View {
        let isPlaying = store.spkPlaying && !store.spkPaused
        return VStack(spacing: 22) {
            if theme == .vinylSpin {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color(white: 0.14), Color(white: 0.04), Color(white: 0.12), Color.black],
                                center: .center,
                                startRadius: 34,
                                endRadius: 138
                            )
                        )
                        .frame(width: 274, height: 274)
                        .overlay {
                            Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.6), radius: 28, y: 14)

                    if let cov = store.spkCoverImage {
                        Image(uiImage: cov)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 112, height: 112)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(LinearGradient(colors: theme.previewColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 112, height: 112)
                    }

                    Circle()
                        .fill(.black)
                        .frame(width: 18, height: 18)
                }
                .rotationEffect(.degrees(isPlaying ? (animT * 36.0).truncatingRemainder(dividingBy: 360.0) : 0))
            } else {
                ZStack {
                    if let cov = store.spkCoverImage {
                        Image(uiImage: cov)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 276, height: 276)
                            .clipped()
                    } else {
                        LinearGradient(colors: theme.previewColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note")
                            .font(.system(size: 72, weight: .light))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .frame(width: 276, height: 276)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                .scaleEffect(isPlaying ? 1.0 : 0.88)
                .animation(.spring(duration: 0.45, bounce: 0.22), value: isPlaying)
            }
        }
    }

    // MARK: - Bottom Apple Music Transport & Volume Deck
    private func bottomTransportDeck(livePos: Double) -> some View {
        let totalDur = max(0.1, store.spkDurationS)
        let shownPos = isScrubbing ? scrubDraftTime : livePos

        return CharmGlassContainer(spacing: 14) {
            VStack(spacing: 12) {
                // Scrubber + Honest Timestamps (never 0:00 / 0:00 when metadata exists!)
                VStack(spacing: 2) {
                    CharmGlassSlider(
                        value: Binding(
                            get: { min(totalDur, max(0, shownPos)) },
                            set: { scrubDraftTime = $0 }
                        ),
                        range: 0...totalDur,
                        tint: primaryFG,
                        trackBackground: primaryFG.opacity(0.22),
                        onEditingChanged: { editing in
                            if editing {
                                scrubDraftTime = livePos
                                isScrubbing = true
                            } else {
                                let target = scrubDraftTime
                                isScrubbing = false
                                userScrollPausedUntil = 0
                                scrollToLiveNonce &+= 1
                                Task { await store.seek(to: target) }
                            }
                        }
                    )

                    HStack {
                        Text(formatTime(shownPos))
                        Spacer()
                        Text(store.spkDurationS > 0.2 ? "-\(formatTime(max(0, store.spkDurationS - shownPos)))" : formatTime(store.spkDurationS))
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(secondaryFG)
                }

                // Main Transport Buttons
                HStack(spacing: 22) {
                    Button {
                        CharmHaptics.shared.selection()
                        store.shuffleEnabled.toggle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(store.shuffleEnabled ? theme.accentColor : secondaryFG)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.light()
                        Task { await store.stepTrack(delta: -1) }
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(primaryFG)
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.medium()
                        Task { await store.togglePlayPause() }
                    } label: {
                        Image(systemName: (store.spkPlaying && !store.spkPaused) ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(primaryFG)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 72, height: 72)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.light()
                        Task { await store.stepTrack(delta: 1) }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(primaryFG)
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.selection()
                        store.repeatMode = (store.repeatMode + 1) % 3
                    } label: {
                        Image(systemName: store.repeatMode == 2 ? "repeat.1" : "repeat")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(store.repeatMode > 0 ? theme.accentColor : secondaryFG)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }

                // Volume Slider Row
                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill")
                        .font(.caption)
                        .foregroundStyle(secondaryFG)

                    CharmGlassSlider(
                        value: Binding(
                            get: { Double(store.spkVolume) },
                            set: { store.setVolume(Int($0.rounded())) }
                        ),
                        range: 0...100,
                        tint: primaryFG.opacity(0.92),
                        trackBackground: primaryFG.opacity(0.20),
                        onEditingChanged: { dragging in
                            store.setVolumeDragging(dragging)
                        }
                    )

                    Image(systemName: "speaker.wave.3.fill")
                        .font(.caption)
                        .foregroundStyle(secondaryFG)
                }

                // Bottom Utility Pills: Output Route (iPhone / Puck) | Lyrics Mode | Theme
                HStack(spacing: 10) {
                    Button {
                        CharmHaptics.shared.medium()
                        let nextTarget = store.spkOutputTarget == "esp" ? "iphone" : "esp"
                        Task { await store.setOutputTarget(nextTarget) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: store.spkOutputTarget == "esp" ? "hifispeaker.fill" : "iphone")
                                .font(.footnote.weight(.semibold))
                            Text(store.spkOutputTarget == "esp" ? "CHARM" : "iPhone")
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(primaryFG)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .charmCapsuleGlass(
                            tint: store.spkOutputTarget == "esp" ? .green.opacity(0.32) : nil,
                            interactive: true
                        )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    CharmAirPlayRouteButton(tint: primaryFG)
                        .frame(width: 40, height: 38)
                        .charmCircleGlass(interactive: true)

                    Spacer()

                    Button {
                        CharmHaptics.shared.selection()
                        withAnimation(.spring(duration: 0.3)) {
                            let all = StageDisplayMode.allCases
                            if let i = all.firstIndex(of: displayMode) {
                                displayMode = all[(i + 1) % all.count]
                            }
                        }
                    } label: {
                        Image(systemName: displayMode == .artwork ? "quote.bubble" : (displayMode == .spotlight ? "text.alignleft" : "quote.bubble.fill"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(primaryFG)
                            .frame(width: 40, height: 38)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.light()
                        showThemePicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "paintpalette.fill")
                                .font(.footnote.weight(.semibold))
                            Text(theme.title)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(primaryFG)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .charmCapsuleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
            }
        }
    }

    // MARK: - Live Visual Theme Picker Sheet
    private var themePickerSheet: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                    ForEach(NativeStageTheme.allCases) { item in
                        let selected = theme == item
                        Button {
                            CharmHaptics.shared.selection()
                            withAnimation(.spring(duration: 0.35, bounce: 0.18)) {
                                theme = item
                                savedThemeRaw = item.rawValue
                            }
                        } label: {
                            VStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: item.previewColors,
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(height: 66)
                                    .overlay {
                                        Text("Aa")
                                            .font(.title3.weight(.bold))
                                            .foregroundStyle(item.isLightSurface ? .black : item.accentColor)
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(selected ? Color.blue : .white.opacity(0.18), lineWidth: selected ? 2.5 : 0.8)
                                    }

                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }
                }
                .padding(16)
            }
            .navigationTitle("Stage Themes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showThemePicker = false }
                }
            }
        }
    }

    // MARK: - Helpers
    private func activeLyricIndex(at t: Double) -> Int {
        guard !store.lyricsLines.isEmpty else { return -1 }
        var best = 0
        for line in store.lyricsLines {
            if line.time <= t + 0.08 {
                best = line.id
            } else {
                break
            }
        }
        return best
    }

    private func startLightSyncLoop() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                await store.refreshStatusNow()
                try? await Task.sleep(nanoseconds: 550_000_000)
            }
        }
    }

    private func formatTime(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 120 Hz GPU-Accelerated Stage Theme Renderer
private struct StageThemeCanvas: View {
    let theme: NativeStageTheme
    let time: Double
    let isPlaying: Bool
    let energy: Double
    let palette: [Color]
    let coverImage: UIImage?

    var body: some View {
        ZStack {
            switch theme {
            case .paperEditorial:
                LinearGradient(
                    colors: [
                        Color(red: 0.965, green: 0.945, blue: 0.898),
                        Color(red: 0.925, green: 0.896, blue: 0.835)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

            case .appleAmbient:
                GeometryReader { geo in
                    ZStack {
                        Color(red: 0.04, green: 0.05, blue: 0.11)
                        if let cov = coverImage {
                            Image(uiImage: cov)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .blur(radius: 44)
                                .saturation(1.5)
                                .opacity(0.68)
                                .drawingGroup()
                        }
                        animatedOrbsCanvas(colors: palette, speed: 0.32)
                        Color.black.opacity(0.24)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }

            case .obsidianMinimal:
                Color.black

            case .vinylSpin:
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.15, green: 0.09, blue: 0.06), Color(red: 0.04, green: 0.03, blue: 0.03)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    animatedOrbsCanvas(colors: [Color.orange.opacity(0.55), Color.brown.opacity(0.45)], speed: 0.25)
                }

            case .auroraSilk:
                ZStack {
                    Color(red: 0.02, green: 0.05, blue: 0.10)
                    auroraCanvas
                }

            case .neonTokyo:
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.03, blue: 0.22), Color(red: 0.03, green: 0.05, blue: 0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    neonRainCanvas
                }

            case .starfield:
                ZStack {
                    Color(red: 0.01, green: 0.02, blue: 0.06)
                    starfieldCanvas
                }

            case .sakuraDrift:
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.24, green: 0.09, blue: 0.19), Color(red: 0.07, green: 0.04, blue: 0.11)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    sakuraCanvas
                }

            case .waveformRiver:
                ZStack {
                    Color(red: 0.02, green: 0.05, blue: 0.13)
                    waveformCanvas
                }

            case .chromeY2K:
                ZStack {
                    Color(red: 0.06, green: 0.07, blue: 0.12)
                    animatedOrbsCanvas(
                        colors: [
                            Color(red: 0.50, green: 0.58, blue: 0.84),
                            Color(red: 0.34, green: 0.28, blue: 0.56),
                            Color(red: 0.24, green: 0.42, blue: 0.62)
                        ],
                        speed: 0.45
                    )
                }

            case .goldenHour:
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.48, green: 0.20, blue: 0.12), Color(red: 0.12, green: 0.06, blue: 0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    animatedOrbsCanvas(
                        colors: [Color.orange.opacity(0.65), Color.yellow.opacity(0.35), Color.pink.opacity(0.35)],
                        speed: 0.28
                    )
                }

            case .quranNoor:
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.03, green: 0.15, blue: 0.13), Color(red: 0.01, green: 0.05, blue: 0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    animatedOrbsCanvas(
                        colors: [
                            Color(red: 0.12, green: 0.58, blue: 0.44).opacity(0.45),
                            Color(red: 0.85, green: 0.68, blue: 0.28).opacity(0.28)
                        ],
                        speed: 0.18
                    )
                }
            }
        }
    }

    private func animatedOrbsCanvas(colors: [Color], speed: Double) -> some View {
        let t = isPlaying ? time * speed : time * speed * 0.18
        let boost = 0.85 + energy * 0.35
        return Canvas { ctx, size in
            for (i, col) in colors.enumerated() {
                let phase = Double(i) * 2.1
                let cx = size.width * (0.5 + 0.34 * sin(t + phase))
                let cy = size.height * (0.45 + 0.30 * cos(t * 0.8 + phase))
                let radius = min(size.width, size.height) * 0.52 * CGFloat(boost)
                let rect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [col.opacity(0.55), col.opacity(0.0)]),
                        center: CGPoint(x: cx, y: cy),
                        startRadius: 8,
                        endRadius: radius
                    )
                )
            }
        }
    }

    private var auroraCanvas: some View {
        let t = isPlaying ? time * 0.65 : time * 0.15
        return Canvas { ctx, size in
            let ribbons: [(Color, Double, Double)] = [
                (Color(red: 0.18, green: 0.92, blue: 0.72), 0.30, 0.0),
                (Color(red: 0.32, green: 0.54, blue: 1.0), 0.46, 1.8),
                (Color(red: 0.68, green: 0.34, blue: 0.96), 0.62, 3.4)
            ]
            for (color, yFrac, off) in ribbons {
                var path = Path()
                let baseY = size.height * yFrac
                let amp = (36.0 + energy * 42.0)
                path.move(to: CGPoint(x: 0, y: baseY))
                let steps = 28
                for s in 0...steps {
                    let frac = Double(s) / Double(steps)
                    let x = size.width * frac
                    let y = baseY + sin(frac * 4.5 + t + off) * amp + cos(frac * 2.3 - t * 0.7 + off) * (amp * 0.45)
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                ctx.stroke(path, with: .color(color.opacity(0.32)), lineWidth: 56)
                ctx.stroke(path, with: .color(color.opacity(0.50)), lineWidth: 14)
            }
        }
        .blur(radius: 26)
    }

    private var neonRainCanvas: some View {
        let speed = isPlaying ? 280.0 : 90.0
        return Canvas { ctx, size in
            for i in 0..<34 {
                let seed = Double(i * 137)
                let x = CGFloat((seed.truncatingRemainder(dividingBy: 97.0)) / 97.0) * size.width
                let len = CGFloat(38 + (i % 5) * 18)
                let yRaw = (time * speed * (0.7 + Double(i % 4) * 0.2) + seed * 19.0)
                let y = CGFloat(yRaw.truncatingRemainder(dividingBy: Double(size.height + 160))) - 80
                let col = (i % 2 == 0)
                    ? Color(red: 1.0, green: 0.24, blue: 0.70).opacity(0.45)
                    : Color(red: 0.24, green: 0.88, blue: 1.0).opacity(0.45)
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x, y: y + len))
                ctx.stroke(p, with: .color(col), lineWidth: 2)
            }
        }
    }

    private var starfieldCanvas: some View {
        let speed = isPlaying ? 0.42 : 0.10
        return Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.48
            for i in 0..<64 {
                let angle = Double(i) * 2.39996
                let z = (time * speed + Double(i) * 0.17).truncatingRemainder(dividingBy: 1.0)
                let r = CGFloat(z * z) * max(size.width, size.height) * 0.72
                let x = cx + cos(angle) * r
                let y = cy + sin(angle) * r
                let dotSize = CGFloat(1.2 + z * 3.4)
                let alpha = min(1.0, z * 1.4)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: dotSize, height: dotSize)),
                    with: .color(.white.opacity(alpha * 0.85))
                )
            }
        }
    }

    private var sakuraCanvas: some View {
        let speed = isPlaying ? 58.0 : 22.0
        return Canvas { ctx, size in
            for i in 0..<26 {
                let seed = Double(i * 73)
                let yRaw = (time * speed * (0.75 + Double(i % 3) * 0.2) + seed * 29.0)
                let y = CGFloat(yRaw.truncatingRemainder(dividingBy: Double(size.height + 80))) - 40
                let baseX = CGFloat((seed.truncatingRemainder(dividingBy: 89.0)) / 89.0) * size.width
                let sway = CGFloat(sin(time * 1.1 + seed) * 28.0)
                let petalW = CGFloat(10 + (i % 4) * 3)
                let petalH = petalW * 0.62
                let rect = CGRect(x: baseX + sway, y: y, width: petalW, height: petalH)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .color(Color(red: 1.0, green: 0.74, blue: 0.86).opacity(0.45))
                )
            }
        }
    }

    private var waveformCanvas: some View {
        let t = isPlaying ? time * 2.6 : time * 0.5
        return Canvas { ctx, size in
            let midY = size.height * 0.52
            let layers: [(Color, Double, Double)] = [
                (Color.cyan, 1.0, 0.0),
                (Color.blue, 0.75, 1.4),
                (Color.purple, 0.55, 2.7)
            ]
            for (col, scale, phase) in layers {
                var p = Path()
                let amp = (28.0 + energy * 72.0) * scale
                let steps = 48
                for s in 0...steps {
                    let frac = Double(s) / Double(steps)
                    let x = size.width * frac
                    let env = sin(frac * .pi)
                    let y = midY + sin(frac * 8.0 + t + phase) * amp * env
                    if s == 0 { p.move(to: CGPoint(x: x, y: y)) }
                    else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(p, with: .color(col.opacity(0.55)), lineWidth: 3.5)
            }
        }
    }
}
