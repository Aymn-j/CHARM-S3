import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NativeVoiceNoteItem: Identifiable, Equatable {
    let id: String
    let title: String
    let durationS: Double
    let createdAt: Int
}

/// 100% Native iOS 26 Liquid Glass Audio & Voice Notes Studio (§4.1.2).
/// Clean Apple Music-inspired Now Playing hero card, route picker (iPhone / Puck),
/// EQ & Sleep Timer sheets, searchable Track List with native Files/folder import,
/// and dedicated Voice Notes recorder — zero technical clutter on primary screens!
struct NativeAudioView: View {
    @ObservedObject var store: CharmNativeStore

    private enum AudioPane: String, CaseIterable {
        case music = "Music"
        case notes = "Voice Notes"
    }

    @State private var pane: AudioPane = .music
    @State private var searchText: String = ""
    @State private var showImporter: Bool = false
    @State private var showEqSheet: Bool = false
    @State private var showSettings: Bool = false
    @State private var importProgressText: String? = nil
    @State private var dragProgress: Double? = nil
    @State private var eqMode: String = "flat"
    @State private var sleepMinutes: Int = 0
    @State private var renamingTrack: NativeTrackSummary? = nil
    @State private var renameText: String = ""
    @State private var voiceNotes: [NativeVoiceNoteItem] = []
    @State private var voiceNoteTitle: String = ""
    @State private var sharePayload: CharmSharePayload? = nil

    private let eqPresets: [(id: String, label: String)] = [
        ("flat", "Flat"), ("studio", "Studio"), ("night_soft", "Night Soft"),
        ("bass", "Bass+"), ("bass_boost", "Bass++"), ("xo_night", "XO Night"),
        ("rnb_glow", "R&B Glow"), ("cinema", "Cinema"), ("lofi_warm", "Lo-Fi Warm"),
        ("karaoke", "Karaoke"), ("vocal", "Vocal"), ("voice_hd", "Voice HD"),
        ("pop", "Pop"), ("jazz", "Jazz"), ("acoustic", "Acoustic"), ("electronic", "Electronic")
    ]

    private var filteredTracks: [NativeTrackSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.tracks }
        return store.tracks.filter {
            $0.name.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Subtle dominant-color ambient glow behind the whole Audio tab
            LinearGradient(
                colors: [
                    (store.coverPalette.first ?? Color(red: 0.10, green: 0.16, blue: 0.34)).opacity(0.45),
                    Color(red: 0.024, green: 0.036, blue: 0.072),
                    Color(red: 0.018, green: 0.026, blue: 0.052)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                if pane == .music {
                    musicBody
                } else {
                    voiceNotesBody
                }
            }

            if let prog = importProgressText {
                HStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(prog)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .charmCapsuleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.35))
                .padding(.top, 68)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0.2), value: pane)
        .animation(.snappy, value: importProgressText)
        .onAppear {
            store.refreshLibraryFromVault()
            reloadVoiceNotes()
            let spk = PhoneMusicVault.shared.speakerStatusJSON()
            if let eq = spk["eq_mode"] as? String, !eq.isEmpty { eqMode = eq }
            let rem = (spk["sleep_remaining_s"] as? Double) ?? 0
            sleepMinutes = rem > 30 ? Int((rem / 60.0).rounded()) : 0
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio, .folder, .mp3, .mpeg4Audio, .wav],
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                importSelectedURLs(urls)
            }
        }
        .sheet(isPresented: $showEqSheet) {
            eqSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings) {
            NativeSettingsView(store: store, currentScreenName: "Audio")
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.items)
        }
        .charmToastOverlay(store.toastMessage)
        .alert("Rename Track", isPresented: Binding(
            get: { renamingTrack != nil },
            set: { if !$0 { renamingTrack = nil } }
        )) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let tr = renamingTrack, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    _ = PhoneMusicVault.shared.updateTrack(tid: tr.id, name: renameText, artist: nil)
                    store.refreshLibraryFromVault()
                }
                renamingTrack = nil
            }
            Button("Cancel", role: .cancel) { renamingTrack = nil }
        }
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        CharmGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(AudioPane.allCases, id: \.self) { p in
                        let sel = (pane == p)
                        Button {
                            CharmHaptics.shared.selection()
                            pane = p
                            if p == .notes { reloadVoiceNotes() }
                        } label: {
                            Text(p.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(sel ? .white : .white.opacity(0.66))
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .charmCapsuleGlass(
                                    tint: sel ? Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.36) : nil,
                                    interactive: true,
                                    clear: !sel
                                )
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }
                }
                .padding(3)
                .charmCapsuleGlass()

                Spacer()

                if pane == .music {
                    Button {
                        CharmHaptics.shared.light()
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }

                Button {
                    CharmHaptics.shared.light()
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var musicBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                nowPlayingCard

                // Search bar when library has tracks
                if store.tracks.count > 4 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.white.opacity(0.55))
                        TextField("Search songs or artists", text: $searchText)
                            .foregroundStyle(.white)
                            .textInputAutocapitalization(.never)
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .charmCapsuleGlass()
                }

                if filteredTracks.isEmpty {
                    emptyMusicCard
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredTracks) { tr in
                            trackRow(tr)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 118)
        }
    }

    private var nowPlayingCard: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !(store.spkPlaying && !store.spkPaused))) { _ in
            let elapsed = dragProgress ?? store.interpolatedElapsedS
            let dur = max(1.0, store.spkDurationS)
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    // Cover Art (tap opens Full-Screen Native Lyrics Stage!)
                    Button {
                        CharmHaptics.shared.medium()
                        store.onRequestOpenStage?(store.spkTrackId.isEmpty ? nil : store.spkTrackId)
                    } label: {
                        ZStack {
                            if let img = store.spkCoverImage {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipped()
                            } else {
                                LinearGradient(
                                    colors: [Color(red: 0.22, green: 0.36, blue: 0.65), Color(red: 0.14, green: 0.18, blue: 0.36)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                .frame(width: 72, height: 72)
                                Image(systemName: "music.note")
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.spkTitle.isEmpty ? "Ready to Play" : store.spkTitle)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if !store.spkArtist.isEmpty {
                            Text(store.spkArtist)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            // Clean output route toggle (iPhone / CHARM)
                            Button {
                                CharmHaptics.shared.medium()
                                let next = store.spkOutputTarget == "esp" ? "iphone" : "esp"
                                Task { await store.setOutputTarget(next) }
                            } label: {
                                Label(
                                    store.spkOutputTarget == "esp" ? "CHARM" : "iPhone",
                                    systemImage: store.spkOutputTarget == "esp" ? "hifispeaker.fill" : "iphone"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .charmCapsuleGlass(
                                    tint: store.spkOutputTarget == "esp" ? .green.opacity(0.32) : Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.28),
                                    interactive: true
                                )
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())

                            // Native Apple Bluetooth / AirPlay Speaker Picker (JBL Go 3, AirPods, HomePod)
                            CharmAirPlayRouteButton(tint: .white)
                                .frame(width: 30, height: 28)
                                .charmCapsuleGlass(interactive: true)

                            Button {
                                CharmHaptics.shared.light()
                                store.onRequestOpenStage?(store.spkTrackId.isEmpty ? nil : store.spkTrackId)
                            } label: {
                                Label("Stage", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .charmCapsuleGlass(interactive: true)
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 0)
                }

                // Scrubber
                VStack(spacing: 0) {
                    CharmGlassSlider(
                        value: Binding(
                            get: { min(dur, max(0, elapsed)) },
                            set: { dragProgress = $0 }
                        ),
                        range: 0...dur,
                        tint: .white,
                        onEditingChanged: { editing in
                            if !editing, let target = dragProgress {
                                dragProgress = nil
                                Task { await store.seek(to: target) }
                            }
                        }
                    )
                    HStack {
                        Text(formatTime(elapsed))
                        Spacer()
                        Text(store.spkDurationS > 0.5 ? "-\(formatTime(max(0, store.spkDurationS - elapsed)))" : "Live")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .offset(y: -8)
                }

                // Transport Row
                CharmGlassContainer(spacing: 16) {
                    HStack(spacing: 18) {
                        Button {
                            CharmHaptics.shared.light()
                            showEqSheet = true
                        } label: {
                            Image(systemName: "slider.vertical.3")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 44, height: 44)
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        Button {
                            CharmHaptics.shared.light()
                            Task { await store.skipTrack(delta: -1) }
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        Button {
                            CharmHaptics.shared.medium()
                            Task { await store.togglePlayPause() }
                        } label: {
                            Image(systemName: (store.spkPlaying && !store.spkPaused) ? "pause.fill" : "play.fill")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 60, height: 60)
                                .charmCircleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.42), interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        Button {
                            CharmHaptics.shared.light()
                            Task { await store.skipTrack(delta: 1) }
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())

                        Menu {
                            Button("Off") { setSleep(0) }
                            Button("15 Minutes") { setSleep(15) }
                            Button("30 Minutes") { setSleep(30) }
                            Button("60 Minutes") { setSleep(60) }
                        } label: {
                            Image(systemName: sleepMinutes > 0 ? "moon.zzz.fill" : "moon.zzz")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(sleepMinutes > 0 ? Color(red: 0.376, green: 0.722, blue: 1.0) : .white.opacity(0.85))
                                .frame(width: 44, height: 44)
                                .charmCircleGlass(interactive: true)
                        }
                    }
                }

                // Volume Slider
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                    CharmGlassSlider(
                        value: Binding(
                            get: { Double(store.spkVolume) },
                            set: { store.setVolume(Int($0.rounded())) }
                        ),
                        range: 0...100,
                        tint: .white.opacity(0.9),
                        onEditingChanged: { store.setVolumeDragging($0) }
                    )
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(16)
            .charmRectGlass(cornerRadius: 28)
        }
    }

    private func trackRow(_ tr: NativeTrackSummary) -> some View {
        let isActive = (tr.id == store.spkTrackId && store.spkLoaded)
        return HStack(spacing: 12) {
            TrackCoverThumb(trackId: tr.id, hasCover: tr.hasCover)

            VStack(alignment: .leading, spacing: 2) {
                Text(tr.name)
                    .font(.subheadline.weight(isActive ? .bold : .semibold))
                    .foregroundStyle(isActive ? Color(red: 0.376, green: 0.722, blue: 1.0) : .white)
                    .lineLimit(1)
                if !tr.artist.isEmpty && tr.artist != "iPhone Library" {
                    Text(tr.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if tr.durationS > 1 {
                Text(formatTime(tr.durationS))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
            }

            Menu {
                Button {
                    store.onRequestOpenStage?(tr.id)
                } label: {
                    Label("Open Lyrics Stage", systemImage: "sparkles")
                }
                Button {
                    _ = PhoneMusicVault.shared.toggleFav(tid: tr.id)
                    store.refreshLibraryFromVault()
                } label: {
                    Label(tr.fav ? "Remove Favorite" : "Favorite", systemImage: tr.fav ? "heart.slash" : "heart")
                }
                Button {
                    renameText = tr.name
                    renamingTrack = tr
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    _ = PhoneMusicVault.shared.deleteTrack(tid: tr.id)
                    store.refreshLibraryFromVault()
                    CharmHaptics.shared.medium()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isActive ? Color.white.opacity(0.10) : Color.white.opacity(0.04))
        )
        .onTapGesture {
            CharmHaptics.shared.light()
            Task { await store.playTrack(tr.id) }
        }
    }

    private var emptyMusicCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.white.opacity(0.4))
            Text(searchText.isEmpty ? "Your Music Library is Empty" : "No Matching Songs")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Import songs or an entire album folder from Files to play on your iPhone, Bluetooth speaker, or CHARM.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
            if searchText.isEmpty {
                Button {
                    CharmHaptics.shared.medium()
                    showImporter = true
                } label: {
                    Label("Import Music", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .charmCapsuleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.38), interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .charmRectGlass(cornerRadius: 24)
    }

    // MARK: - Voice Notes Pane
    private var voiceNotesBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.isLectureRecording ? "Recording Voice Note…" : "Voice Notes")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(store.isLectureRecording
                                 ? formatTime(store.lectureElapsedS)
                                 : (store.connected ? "Records cleanly through CHARM's microphone" : "Records directly with your iPhone microphone"))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(store.isLectureRecording ? .red : .white.opacity(0.68))
                        }
                        Spacer()
                        Button {
                            CharmHaptics.shared.heavy()
                            Task {
                                await toggleVoiceNote()
                            }
                        } label: {
                            Image(systemName: store.isLectureRecording ? "stop.fill" : "mic.fill")
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                                .charmCircleGlass(
                                    tint: store.isLectureRecording ? .red.opacity(0.55) : Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.42),
                                    interactive: true
                                )
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }

                    if !store.isLectureRecording {
                        TextField("Note title (optional)", text: $voiceNoteTitle)
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(16)
                .charmRectGlass(cornerRadius: 24)

                if voiceNotes.isEmpty {
                    Text("Saved voice notes and lectures will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 24)
                } else {
                    VStack(spacing: 8) {
                        ForEach(voiceNotes) { note in
                            HStack(spacing: 12) {
                                Image(systemName: "waveform")
                                    .font(.headline)
                                    .foregroundStyle(Color(red: 0.376, green: 0.722, blue: 1.0))
                                    .frame(width: 42, height: 42)
                                    .charmCircleGlass()

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(note.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(formatTime(note.durationS))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.6))
                                }

                                Spacer()

                                let playingNote = store.spkPlaying && !store.spkPaused && store.spkTrackId == note.id
                                Button {
                                    CharmHaptics.shared.light()
                                    Task {
                                        if playingNote {
                                            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/stop", body: [:])
                                        } else {
                                            let encId = note.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? note.id
                                            let res = await CharmStudioRouter.shared.invokeNativeAPI(
                                                path: "/api/lectures/\(encId)/play_speaker",
                                                body: ["target": store.spkOutputTarget, "volume": store.spkVolume]
                                            )
                                            if let detail = res["detail"] as? String {
                                                store.showToast(detail)
                                            }
                                        }
                                        await store.refreshStatusNow()
                                    }
                                } label: {
                                    Image(systemName: playingNote ? "stop.fill" : "play.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(.white)
                                        .frame(width: 38, height: 38)
                                        .charmCircleGlass(tint: playingNote ? .orange.opacity(0.35) : nil, interactive: true)
                                }
                                .buttonStyle(CharmInteractiveButtonStyle())

                                Menu {
                                    if let u = PhoneLectureVault.shared.fileURL(id: note.id) {
                                        Button {
                                            sharePayload = CharmSharePayload(items: [u])
                                        } label: {
                                            Label("Share", systemImage: "square.and.arrow.up")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        _ = PhoneLectureVault.shared.deleteLecture(id: note.id)
                                        reloadVoiceNotes()
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundStyle(.white.opacity(0.65))
                                        .frame(width: 34, height: 34)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 118)
        }
    }

    private var eqSheet: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(eqPresets, id: \.id) { p in
                        let sel = (eqMode == p.id)
                        Button {
                            CharmHaptics.shared.selection()
                            eqMode = p.id
                            PhoneMusicVault.shared.setEq(p.id)
                        } label: {
                            Text(p.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .charmCapsuleGlass(
                                    tint: sel ? Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.42) : nil,
                                    interactive: true
                                )
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                    }
                }
                .padding(16)
            }
            .navigationTitle("Sound Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showEqSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func setSleep(_ mins: Int) {
        CharmHaptics.shared.selection()
        sleepMinutes = mins
        PhoneMusicVault.shared.setSleepTimer(minutes: mins)
        store.showToast(mins > 0 ? "Sleep timer set for \(mins) min" : "Sleep timer off")
    }

    private func toggleVoiceNote() async {
        if store.isLectureRecording {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/lecture/stop", body: [:])
            voiceNoteTitle = ""
            reloadVoiceNotes()
        } else {
            let t = voiceNoteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = await CharmStudioRouter.shared.invokeNativeAPI(
                path: "/api/lecture/start",
                body: ["title": t.isEmpty ? "Voice Note" : t]
            )
        }
        await store.refreshStatusNow()
    }

    private func reloadVoiceNotes() {
        let raw = PhoneLectureVault.shared.listLectures()
        voiceNotes = raw.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            return NativeVoiceNoteItem(
                id: id,
                title: (r["title"] as? String) ?? id,
                durationS: (r["duration_s"] as? Double) ?? 0.0,
                createdAt: (r["created_at"] as? Int) ?? 0
            )
        }
    }

    private func importSelectedURLs(_ urls: [URL]) {
        let audioExts: Set<String> = ["mp3", "m4a", "wav", "flac", "aac", "ogg", "mp4", "opus"]
        importProgressText = "Scanning files…"
        Task.detached(priority: .userInitiated) {
            // Keep parent folder security scopes active until ALL files finish copying!
            var scopedParents: [URL] = []
            defer {
                for s in scopedParents { s.stopAccessingSecurityScopedResource() }
            }
            var collected: [URL] = []
            var folderName: String? = nil
            for u in urls {
                if u.startAccessingSecurityScopedResource() {
                    scopedParents.append(u)
                }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    folderName = u.lastPathComponent
                    if let en = FileManager.default.enumerator(
                        at: u,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        while let obj = en.nextObject() {
                            guard let f = obj as? URL else { continue }
                            if f.lastPathComponent.hasPrefix("._") { continue }
                            if audioExts.contains(f.pathExtension.lowercased()) {
                                collected.append(f)
                            }
                        }
                    }
                } else if !u.lastPathComponent.hasPrefix("._") && audioExts.contains(u.pathExtension.lowercased()) {
                    collected.append(u)
                }
            }
            collected.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            var pid = "p_default"
            if let fn = folderName, !fn.isEmpty {
                pid = PhoneMusicVault.shared.findOrCreatePlaylist(name: fn)
            }
            var added = 0
            var skippedDupes = 0
            for (idx, fileURL) in collected.enumerated() {
                let childScoped = fileURL.startAccessingSecurityScopedResource()
                defer { if childScoped { fileURL.stopAccessingSecurityScopedResource() } }
                await MainActor.run {
                    self.importProgressText = "Importing \(idx + 1) of \(collected.count)…"
                }
                if let (tr, _) = PhoneMusicVault.shared.importLocalFileURL(fileURL, playlistId: pid) {
                    if (tr["duplicate"] as? Bool) == true {
                        skippedDupes += 1
                    } else {
                        added += 1
                    }
                }
            }
            await MainActor.run {
                self.importProgressText = nil
                self.store.refreshLibraryFromVault()
                CharmHaptics.shared.success()
                if added > 0 && skippedDupes > 0 {
                    self.store.showToast("Added \(added) new · skipped \(skippedDupes) duplicate\(skippedDupes == 1 ? "" : "s")")
                } else if added > 0 {
                    self.store.showToast("Added \(added) track\(added == 1 ? "" : "s")")
                } else if skippedDupes > 0 {
                    self.store.showToast("Already in library (\(skippedDupes) duplicate\(skippedDupes == 1 ? "" : "s") skipped)")
                } else {
                    self.store.showToast("No audio files found")
                }
            }
        }
    }

    private func formatTime(_ secs: Double) -> String {
        let s = max(0, Int(floor(secs)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct TrackCoverThumb: View {
    let trackId: String
    let hasCover: Bool
    @State private var img: UIImage? = nil

    var body: some View {
        ZStack {
            if let img {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 46, height: 46)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [Color(red: 0.18, green: 0.28, blue: 0.50), Color(red: 0.10, green: 0.14, blue: 0.28)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: 46, height: 46)
                Image(systemName: "music.note")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .task(id: "\(trackId)_\(hasCover)") {
            guard hasCover else { img = nil; return }
            let tid = trackId
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                PhoneMusicVault.shared.coverData(tid: tid).flatMap { UIImage(data: $0) }
            }.value
            await MainActor.run { self.img = loaded }
        }
    }
}
