import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct NativeSurahItem: Identifiable, Equatable {
    let id: Int
    let nameSimple: String
    let nameArabic: String
    let translatedName: String
    let versesCount: Int
    let revelationPlace: String
}

private struct NativeAyahItem: Identifiable, Equatable {
    let id: String
    let number: Int
    let arabic: String
    let translation: String
}

private struct NativeRadioItem: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let category: String
    let url: String
    let fav: Bool
    let isCustom: Bool
}

/// 100% Offline-First iOS 26 Liquid Glass Quran Companion & 24/7 Live Radio.
/// All 114 Surahs (6,236 verified Uthmani Arabic ayahs + Sahih International translations)
/// and 11 starter Mishary Alafasy recitations are bundled locally for Airplane Mode & CHARM Wi-Fi.
struct NativeQuranView: View {
    @ObservedObject var store: CharmNativeStore

    private enum QuranPane: String, CaseIterable {
        case home = "Quran"
        case read = "Read"
        case radio = "Radio"
    }

    private struct SunnahShortcut: Identifiable {
        let id: Int
        let label: String
        let badge: String
    }

    private let shortcuts: [SunnahShortcut] = [
        SunnahShortcut(id: 1, label: "Al-Fatihah", badge: "Opening"),
        SunnahShortcut(id: 67, label: "Al-Mulk", badge: "Night Protection"),
        SunnahShortcut(id: 18, label: "Al-Kahf", badge: "Friday Sunnah"),
        SunnahShortcut(id: 36, label: "Ya-Sin", badge: "Heart of Quran"),
        SunnahShortcut(id: 55, label: "Ar-Rahman", badge: "Mercy & Peace"),
        SunnahShortcut(id: 112, label: "Al-Ikhlas", badge: "Quick Sync")
    ]

    private let reciters: [(key: String, name: String)] = [
        ("alafasy", "Mishary Alafasy"),
        ("dosari", "Yasser Al-Dosari"),
        ("basit", "Abdul Basit"),
        ("maher", "Maher Al-Muaiqly"),
        ("sudais", "Abdur-Rahman as-Sudais")
    ]

    @State private var pane: QuranPane = .home
    @State private var surahs: [NativeSurahItem] = []
    @State private var searchText: String = ""
    @State private var onlyOfflineAudio: Bool = false
    @State private var selectedReciter: String = QuranOfflineVault.shared.lastReadReciter()
    @State private var selectedSurah: Int = QuranOfflineVault.shared.lastReadSurah()
    @State private var surahNameSimple: String = "Al-Fatihah"
    @State private var surahNameArabic: String = "الفاتحة"
    @State private var surahPlace: String = "Makkah"
    @State private var verses: [NativeAyahItem] = []
    @State private var pendingScrollVerseKey: String? = nil
    @State private var showTranslation: Bool = true
    @State private var autoFollow: Bool = true
    @State private var arabicFontSize: Double = QuranOfflineVault.shared.savedArabicFontSize()
    @State private var verseTimes: [String: Double] = [:]
    @State private var offlineSurahs: Set<Int> = []
    @State private var offlineMB: Double = 0.0
    @State private var downloadingSurahs: Set<Int> = []
    @State private var batchDownloadLabel: String? = nil
    @State private var bookmarks: [String] = QuranOfflineVault.shared.bookmarkedVerseKeys()
    @State private var streakDays: Int = 0
    @State private var todayVerses: Int = 0
    @State private var dailyGoal: Int = 10
    @State private var isScrubbingAudio: Bool = false
    @State private var scrubFraction: Double = 0.0
    @State private var showImportAudioPicker: Bool = false
    @State private var stations: [NativeRadioItem] = []
    @State private var radioFilter: String = "all"
    @State private var showAddRadio: Bool = false
    @State private var newStationName: String = ""
    @State private var newStationUrl: String = ""
    @State private var showSettings: Bool = false

    private var filteredSurahs: [NativeSurahItem] {
        let base = onlyOfflineAudio ? surahs.filter { offlineSurahs.contains($0.id) } : surahs
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            String($0.id) == q ||
            $0.nameSimple.lowercased().contains(q) ||
            $0.translatedName.lowercased().contains(q) ||
            $0.nameArabic.contains(q)
        }
    }

    private var filteredStations: [NativeRadioItem] {
        if radioFilter == "all" { return stations }
        return stations.filter { $0.category == radioFilter }
    }

    private var isPlayingCurrentSurah: Bool {
        store.spkPlaying && !store.spkPaused && store.spkTrackId.hasPrefix("q_\(selectedSurah)_")
    }

    private var isQuranLoadedInPlayer: Bool {
        store.spkLoaded && store.spkTrackId.hasPrefix("q_")
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.03, green: 0.11, blue: 0.14),
                    Color(red: 0.022, green: 0.042, blue: 0.075),
                    Color(red: 0.016, green: 0.025, blue: 0.050)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                switch pane {
                case .home:
                    homeBody
                case .read:
                    mushafBody
                case .radio:
                    radioBody
                }
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0.2), value: pane)
        .onAppear {
            loadHabits()
            reloadStations()
            loadOfflineCatalogAsync()
        }
        .charmToastOverlay(store.toastMessage)
        .onChange(of: selectedReciter) { _, nextRec in
            QuranOfflineVault.shared.saveLastRead(surah: selectedSurah, reciter: nextRec)
            refreshOfflineBadges()
        }
        .sheet(isPresented: $showSettings) {
            NativeSettingsView(store: store, currentScreenName: "Quran")
        }
        .sheet(isPresented: $showAddRadio) {
            addStationSheet
        }
        .fileImporter(
            isPresented: $showImportAudioPicker,
            allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let picked = urls.first {
                importOfflineSurahAudio(url: picked)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Top Bar
    private var topBar: some View {
        CharmGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(QuranPane.allCases, id: \.self) { p in
                        let sel = (pane == p)
                        Button {
                            CharmHaptics.shared.selection()
                            pane = p
                            if p == .read && verses.isEmpty { loadSurahOffline(selectedSurah) }
                            if p == .radio { reloadStations() }
                        } label: {
                            Text(p.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(sel ? .white : .white.opacity(0.66))
                                .padding(.horizontal, 11)
                                .frame(height: 36)
                                .charmCapsuleGlass(
                                    tint: sel ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.36) : nil,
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

                // Bluetooth / AirPlay audio output picker (JBL Go 3, AirPods, iPhone)
                CharmAirPlayRouteButton(tint: .white)
                    .frame(width: 38, height: 38)
                    .charmCircleGlass(interactive: true)

                // iPhone vs CHARM speaker quick switch
                Button {
                    CharmHaptics.shared.medium()
                    let next = store.spkOutputTarget == "esp" ? "iphone" : "esp"
                    Task { await store.setOutputTarget(next) }
                } label: {
                    Image(systemName: store.spkOutputTarget == "esp" ? "hifispeaker.fill" : "iphone")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(store.spkOutputTarget == "esp" ? .green : .white)
                        .frame(width: 38, height: 38)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Button {
                    CharmHaptics.shared.light()
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    // MARK: - Quran Home
    private var homeBody: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Daily Habits Ring + Continue Reading Card
                HStack(spacing: 14) {
                    ZStack {
                        let pct = min(1.0, Double(todayVerses) / Double(max(1, dailyGoal)))
                        Circle()
                            .stroke(Color.white.opacity(0.14), lineWidth: 7)
                        Circle()
                            .trim(from: 0, to: pct)
                            .stroke(Color(red: 0.22, green: 0.84, blue: 0.62), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int((pct * 100).rounded()))%")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Daily Recitation")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("\(todayVerses) of \(dailyGoal) verses · \(streakDays)-day streak")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                    }

                    Spacer()

                    Button {
                        CharmHaptics.shared.light()
                        openSurahForReading(selectedSurah)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Continue")
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                            Image(systemName: "book.fill")
                                .font(.caption2)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .charmCapsuleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.36), interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
                .padding(14)
                .charmRectGlass(cornerRadius: 22)

                // 100% Offline Status & Audio Pack Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.64))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("100% Offline Ready · All 114 Surahs")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text("\(offlineSurahs.count) Surahs ready to listen offline\(offlineMB > 0.05 ? String(format: " · %.1f MB saved", offlineMB) : "")")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.68))
                        }
                        Spacer()
                        Menu {
                            Button {
                                downloadSurahPack([1, 18, 36, 55, 67, 112], label: "Sunnah Pack")
                            } label: {
                                Label("Download Sunnah Pack (6 Surahs)", systemImage: "arrow.down.circle")
                            }
                            Button {
                                downloadSurahPack(Array(78...114), label: "Juz Amma")
                            } label: {
                                Label("Download Juz Amma (78–114)", systemImage: "square.and.arrow.down.on.square")
                            }
                            if offlineMB > 0.05 {
                                Divider()
                                Button(role: .destructive) {
                                    QuranOfflineVault.shared.deleteAllDownloadedAudio()
                                    refreshOfflineBadges()
                                    store.showToast("Cleared extra downloaded audio (starter pack kept)")
                                } label: {
                                    Label("Clear Extra Downloads", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 34, height: 34)
                        }
                    }

                    if let dlStatus = batchDownloadLabel {
                        HStack(spacing: 8) {
                            ProgressView().tint(.white).scaleEffect(0.85)
                            Text(dlStatus)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        let sunnahIds = [1, 18, 36, 55, 67, 112]
                        let missingSunnah = sunnahIds.filter { !offlineSurahs.contains($0) }
                        if !missingSunnah.isEmpty {
                            Button {
                                CharmHaptics.shared.medium()
                                downloadSurahPack(missingSunnah, label: "Sunnah Pack")
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption.weight(.bold))
                                    Text("Download Remaining Sunnah Pack Offline (\(missingSunnah.count))")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .charmCapsuleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.32), interactive: true)
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                    }
                }
                .padding(14)
                .charmRectGlass(cornerRadius: 22)

                // Bookmarks Strip (Offline)
                if !bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Saved Bookmarks")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 4)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(bookmarks, id: \.self) { vk in
                                    Button {
                                        CharmHaptics.shared.selection()
                                        let parts = vk.split(separator: ":")
                                        if let s = Int(parts.first ?? "1") {
                                            pendingScrollVerseKey = vk
                                            openSurahForReading(s)
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "bookmark.fill")
                                                .font(.caption2)
                                                .foregroundStyle(Color(red: 0.30, green: 0.90, blue: 0.68))
                                            Text(bookmarkLabel(for: vk))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 34)
                                        .charmCapsuleGlass(interactive: true)
                                    }
                                    .buttonStyle(CharmInteractiveButtonStyle())
                                }
                            }
                        }
                    }
                }

                // Sunnah Quick Shortcuts (2x3 Grid)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quick Sunnah Shortcuts")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 4)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(shortcuts) { sc in
                            let ready = offlineSurahs.contains(sc.id)
                            Button {
                                CharmHaptics.shared.medium()
                                playAndOpenSurah(sc.id)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(sc.label)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(sc.badge)
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.62))
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: ready ? "checkmark.circle.fill" : "arrow.down.circle")
                                        .font(.caption)
                                        .foregroundStyle(ready ? Color(red: 0.28, green: 0.88, blue: 0.65) : .white.opacity(0.45))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 12)
                                .charmRectGlass(cornerRadius: 18, interactive: true)
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                    }
                }

                // Reciter Picker + Surah Search
                HStack(spacing: 10) {
                    Menu {
                        ForEach(reciters, id: \.key) { r in
                            Button {
                                CharmHaptics.shared.selection()
                                selectedReciter = r.key
                            } label: {
                                if r.key == selectedReciter {
                                    Label(r.name, systemImage: "checkmark")
                                } else {
                                    Text(r.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "person.wave.2.fill")
                                .font(.caption)
                            Text(reciters.first(where: { $0.key == selectedReciter })?.name ?? "Reciter")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .charmCapsuleGlass(interactive: true)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                        TextField("Search Surah or #", text: $searchText)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .textInputAutocapitalization(.never)
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .charmCapsuleGlass()
                }

                // All vs Offline Audio Filter Pills
                HStack(spacing: 8) {
                    Button {
                        CharmHaptics.shared.selection()
                        onlyOfflineAudio = false
                    } label: {
                        Text("All 114 Surahs")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(!onlyOfflineAudio ? .white : .white.opacity(0.65))
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .charmCapsuleGlass(
                                tint: !onlyOfflineAudio ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.34) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.selection()
                        onlyOfflineAudio = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                            Text("Offline Audio (\(offlineSurahs.count))")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(onlyOfflineAudio ? .white : .white.opacity(0.68))
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .charmCapsuleGlass(
                            tint: onlyOfflineAudio ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.34) : nil,
                            interactive: true
                        )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Spacer()
                }

                // 114-Surah Catalog List
                LazyVStack(spacing: 6) {
                    ForEach(filteredSurahs) { s in
                        let hasAudio = offlineSurahs.contains(s.id)
                        let isDl = downloadingSurahs.contains(s.id)
                        let playingThis = store.spkPlaying && !store.spkPaused && store.spkTrackId.hasPrefix("q_\(s.id)_")
                        HStack(spacing: 11) {
                            Text("\(s.id)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(playingThis ? Color(red: 0.28, green: 0.90, blue: 0.66) : .white.opacity(0.75))
                                .frame(width: 34, height: 34)
                                .background(
                                    (playingThis ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.28) : Color.white.opacity(0.08)),
                                    in: Circle()
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(s.nameSimple)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    if hasAudio {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Color(red: 0.28, green: 0.88, blue: 0.65))
                                    }
                                }
                                Text("\(s.translatedName) · \(s.versesCount) ayahs")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.58))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Text(s.nameArabic)
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.92))

                            if !hasAudio {
                                Button {
                                    CharmHaptics.shared.light()
                                    downloadSingleSurah(s.id)
                                } label: {
                                    Group {
                                        if isDl {
                                            ProgressView().tint(.white).scaleEffect(0.75)
                                        } else {
                                            Image(systemName: "arrow.down.to.line")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white.opacity(0.82))
                                        }
                                    }
                                    .frame(width: 32, height: 32)
                                    .charmCircleGlass(interactive: true)
                                }
                                .buttonStyle(CharmInteractiveButtonStyle())
                                .disabled(isDl)
                            }

                            Button {
                                CharmHaptics.shared.medium()
                                if playingThis {
                                    Task { await store.togglePlayPause() }
                                } else {
                                    playAndOpenSurah(s.id)
                                }
                            } label: {
                                Image(systemName: playingThis ? "pause.fill" : "play.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .charmCircleGlass(
                                        tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(hasAudio ? 0.38 : 0.20),
                                        interactive: true
                                    )
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(playingThis ? Color(red: 0.16, green: 0.56, blue: 0.44).opacity(0.20) : Color.white.opacity(0.045))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            CharmHaptics.shared.light()
                            openSurahForReading(s.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 124)
        }
    }

    // MARK: - Mushaf Reader (100% Offline Uthmani Script + Synced Recitation)
    private var mushafBody: some View {
        TimelineView(.animation(minimumInterval: 0.35, paused: !(store.spkPlaying && !store.spkPaused))) { _ in
            let activeKey = computeActiveVerseKey()
            let curHasAudio = offlineSurahs.contains(selectedSurah)
            let isDlCur = downloadingSurahs.contains(selectedSurah)

            VStack(spacing: 0) {
                // Surah Header + Reader Controls
                HStack(spacing: 8) {
                    Button {
                        CharmHaptics.shared.light()
                        pane = .home
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(selectedSurah). \(surahNameSimple)")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("\(surahNameArabic) · \(verses.count) verses · Offline")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        CharmHaptics.shared.selection()
                        showTranslation.toggle()
                    } label: {
                        Text("En")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .charmCircleGlass(
                                tint: showTranslation ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.36) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Menu {
                        Section("Arabic Text Size") {
                            ForEach([20.0, 24.0, 28.0, 32.0, 36.0], id: \.self) { sz in
                                Button {
                                    arabicFontSize = sz
                                    QuranOfflineVault.shared.setArabicFontSize(sz)
                                } label: {
                                    if abs(arabicFontSize - sz) < 0.5 {
                                        Label("\(Int(sz)) pt", systemImage: "checkmark")
                                    } else {
                                        Text("\(Int(sz)) pt")
                                    }
                                }
                            }
                        }
                        Section("Recitation & Offline Audio") {
                            Button {
                                autoFollow.toggle()
                            } label: {
                                Label(autoFollow ? "Auto-Follow Ayah: On" : "Auto-Follow Ayah: Off", systemImage: autoFollow ? "checkmark.circle.fill" : "circle")
                            }
                            if !curHasAudio {
                                Button {
                                    downloadSingleSurah(selectedSurah)
                                } label: {
                                    Label("Download Audio for Offline", systemImage: "arrow.down.circle")
                                }
                            }
                            Button {
                                showImportAudioPicker = true
                            } label: {
                                Label("Import Own Audio from Files", systemImage: "folder.badge.plus")
                            }
                        }
                    } label: {
                        Image(systemName: "textformat.size")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .charmCircleGlass(interactive: true)
                    }

                    Button {
                        CharmHaptics.shared.medium()
                        if isPlayingCurrentSurah {
                            Task { await store.togglePlayPause() }
                        } else {
                            playAndOpenSurah(selectedSurah)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isDlCur {
                                ProgressView().tint(.white).scaleEffect(0.7)
                            } else {
                                Image(systemName: isPlayingCurrentSurah ? "pause.fill" : "play.fill")
                                    .font(.caption.weight(.bold))
                            }
                            Text(isPlayingCurrentSurah ? "Pause" : "Recite")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .charmCapsuleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.42), interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if selectedSurah != 1 && selectedSurah != 9 {
                                Text("بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ")
                                    .font(.system(size: max(22, arabicFontSize), weight: .regular))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .padding(.vertical, 8)
                            }

                            ForEach(verses) { v in
                                let isCur = (v.id == activeKey)
                                let isBm = bookmarks.contains(v.id)
                                VStack(alignment: .trailing, spacing: 8) {
                                    HStack {
                                        Text(v.id)
                                            .font(.caption2.weight(.bold).monospacedDigit())
                                            .foregroundStyle(isCur ? Color(red: 0.30, green: 0.90, blue: 0.68) : .white.opacity(0.5))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.white.opacity(0.08), in: Capsule())

                                        Spacer()

                                        Button {
                                            CharmHaptics.shared.selection()
                                            bookmarks = QuranOfflineVault.shared.toggleBookmark(verseKey: v.id)
                                            store.showToast(bookmarks.contains(v.id) ? "Bookmarked \(v.id)" : "Removed bookmark \(v.id)")
                                        } label: {
                                            Image(systemName: isBm ? "bookmark.fill" : "bookmark")
                                                .font(.caption)
                                                .foregroundStyle(isBm ? Color(red: 0.30, green: 0.90, blue: 0.68) : .white.opacity(0.4))
                                                .frame(width: 28, height: 28)
                                        }
                                    }

                                    Text(v.arabic)
                                        .font(.system(size: arabicFontSize, weight: .regular))
                                        .multilineTextAlignment(.trailing)
                                        .lineSpacing(11)
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, alignment: .trailing)

                                    if showTranslation && !v.translation.isEmpty {
                                        Text(v.translation)
                                            .font(.subheadline)
                                            .multilineTextAlignment(.leading)
                                            .foregroundStyle(.white.opacity(0.74))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(14)
                                .background(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .fill(isCur ? Color(red: 0.16, green: 0.62, blue: 0.48).opacity(0.24) : Color.white.opacity(0.045))
                                )
                                .overlay {
                                    if isCur {
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color(red: 0.24, green: 0.85, blue: 0.64).opacity(0.65), lineWidth: 1)
                                    }
                                }
                                .id(v.id)
                                .onTapGesture {
                                    if let targetT = verseTimes[v.id], store.spkTrackId.hasPrefix("q_\(selectedSurah)_") {
                                        CharmHaptics.shared.selection()
                                        Task { await store.seek(to: targetT) }
                                    }
                                }
                            }

                            // Offline Surah Completion + Prev/Next Navigation Footer
                            VStack(spacing: 10) {
                                Button {
                                    CharmHaptics.shared.success()
                                    let logged = max(1, verses.count)
                                    _ = PhoneMusicVault.shared.logHabit(verses: logged, seconds: 0, surah: selectedSurah, sessionInc: 1)
                                    loadHabits()
                                    store.showToast("Logged \(logged) verses of \(surahNameSimple)")
                                } label: {
                                    Label("Mark \(surahNameSimple) Read (+\(verses.count) verses)", systemImage: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .charmCapsuleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.38), interactive: true)
                                }
                                .buttonStyle(CharmInteractiveButtonStyle())

                                HStack(spacing: 10) {
                                    if selectedSurah > 1 {
                                        Button {
                                            CharmHaptics.shared.light()
                                            openSurahForReading(selectedSurah - 1)
                                        } label: {
                                            Label("Previous Surah", systemImage: "chevron.left")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 40)
                                                .charmCapsuleGlass(interactive: true)
                                        }
                                        .buttonStyle(CharmInteractiveButtonStyle())
                                    }
                                    if selectedSurah < 114 {
                                        Button {
                                            CharmHaptics.shared.light()
                                            openSurahForReading(selectedSurah + 1)
                                        } label: {
                                            HStack(spacing: 5) {
                                                Text("Next Surah")
                                                Image(systemName: "chevron.right")
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 40)
                                            .charmCapsuleGlass(interactive: true)
                                        }
                                        .buttonStyle(CharmInteractiveButtonStyle())
                                    }
                                }
                            }
                            .padding(.top, 8)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, isQuranLoadedInPlayer ? 24 : 36)
                    }
                    .task(id: "\(selectedSurah)_\(pendingScrollVerseKey ?? "")") {
                        if let jump = pendingScrollVerseKey, verses.contains(where: { $0.id == jump }) {
                            pendingScrollVerseKey = nil
                            try? await Task.sleep(nanoseconds: 60_000_000)
                            withAnimation(.easeInOut(duration: 0.3)) {
                                proxy.scrollTo(jump, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: activeKey) { _, nextKey in
                        if autoFollow, let k = nextKey {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(k, anchor: .center)
                            }
                        }
                    }
                }

                // Compact Floating Recitation Player Bar
                if isQuranLoadedInPlayer {
                    quranMiniPlayerBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    private var quranMiniPlayerBar: some View {
        let dur = max(0.0, store.spkDurationS)
        let cur = isScrubbingAudio ? (scrubFraction * dur) : store.interpolatedElapsedS
        let progress = dur > 0.5 ? min(1.0, max(0.0, cur / dur)) : 0.0

        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.spkTitle.isEmpty ? surahNameSimple : store.spkTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(store.spkArtist) · \(formatTime(cur)) / \(formatTime(dur))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    CharmHaptics.shared.light()
                    Task { await store.togglePlayPause() }
                } label: {
                    Image(systemName: (store.spkPlaying && !store.spkPaused) ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .charmCircleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.38), interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Button {
                    CharmHaptics.shared.light()
                    Task {
                        _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/stop", body: [:])
                        await store.refreshStatusNow()
                    }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 34, height: 34)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }

            if dur > 1.0 {
                CharmGlassSlider(
                    value: Binding(
                        get: { progress },
                        set: { scrubFraction = $0 }
                    ),
                    range: 0...1,
                    tint: Color(red: 0.24, green: 0.86, blue: 0.64),
                    onEditingChanged: { editing in
                        isScrubbingAudio = editing
                        if !editing {
                            let target = scrubFraction * dur
                            Task { await store.seek(to: target) }
                        }
                    }
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .charmRectGlass(cornerRadius: 20)
    }

    // MARK: - 24/7 Live Radio
    private var radioBody: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(Color(red: 0.30, green: 0.88, blue: 0.68))
                    Text("Live streams use internet · Quran & Read tabs work 100% offline")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([("all", "All"), ("quran", "Quran 24/7"), ("lofi", "Focus"), ("fm", "Global FM"), ("custom", "Custom")], id: \.0) { cat in
                                let sel = (radioFilter == cat.0)
                                Button {
                                    CharmHaptics.shared.selection()
                                    radioFilter = cat.0
                                } label: {
                                    Text(cat.1)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(sel ? .white : .white.opacity(0.66))
                                        .padding(.horizontal, 14)
                                        .frame(height: 36)
                                        .charmCapsuleGlass(
                                            tint: sel ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.38) : nil,
                                            interactive: true
                                        )
                                }
                                .buttonStyle(CharmInteractiveButtonStyle())
                            }
                        }
                    }

                    Button {
                        CharmHaptics.shared.light()
                        showAddRadio = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }

                LazyVStack(spacing: 8) {
                    ForEach(filteredStations) { st in
                        let playingThis = store.spkPlaying && store.spkTitle == st.name
                        HStack(spacing: 12) {
                            Image(systemName: playingThis ? "waveform" : "radio.fill")
                                .font(.headline)
                                .foregroundStyle(playingThis ? Color(red: 0.24, green: 0.86, blue: 0.64) : .white.opacity(0.75))
                                .frame(width: 44, height: 44)
                                .charmCircleGlass(tint: playingThis ? .green.opacity(0.28) : nil)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(st.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(st.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.58))
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                CharmHaptics.shared.selection()
                                _ = PhoneMusicVault.shared.toggleRadioFav(id: st.id)
                                reloadStations()
                            } label: {
                                Image(systemName: st.fav ? "heart.fill" : "heart")
                                    .foregroundStyle(st.fav ? .pink : .white.opacity(0.45))
                                    .frame(width: 36, height: 36)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(playingThis ? Color.white.opacity(0.11) : Color.white.opacity(0.045))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            CharmHaptics.shared.medium()
                            Task {
                                if playingThis {
                                    _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/stop", body: [:])
                                } else {
                                    _ = await CharmStudioRouter.shared.invokeNativeAPI(
                                        path: "/api/radio/play",
                                        body: ["station_id": st.id, "url": st.url, "name": st.name, "target": store.spkOutputTarget]
                                    )
                                }
                                await store.refreshStatusNow()
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 124)
        }
    }

    private var addStationSheet: some View {
        NavigationStack {
            Form {
                Section("Custom Stream") {
                    TextField("Station Name", text: $newStationName)
                    TextField("Stream URL (https://…)", text: $newStationUrl)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Add Station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { showAddRadio = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add") {
                        let nm = newStationName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let url = newStationUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !nm.isEmpty, !url.isEmpty else { return }
                        _ = PhoneMusicVault.shared.addCustomStation(name: nm, url: url, category: "custom", subtitle: "Custom Stream")
                        newStationName = ""
                        newStationUrl = ""
                        reloadStations()
                        showAddRadio = false
                    }
                    .disabled(newStationName.isEmpty || newStationUrl.isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 100% Offline Data Loading & Audio Downloads (Zero Main-Thread Hitch)
    private func loadOfflineCatalogAsync() {
        let rec = selectedReciter
        let curSurah = selectedSurah
        let needSurahs = surahs.isEmpty
        let needVerses = verses.isEmpty
        Task.detached(priority: .userInitiated) {
            let arr = needSurahs ? QuranOfflineVault.shared.allChaptersJSON() : []
            let parsedSurahs: [NativeSurahItem] = arr.compactMap { s in
                guard let num = s["number"] as? Int else { return nil }
                let rawPlace = ((s["revelation_place"] as? String) ?? "makkah").capitalized
                return NativeSurahItem(
                    id: num,
                    nameSimple: (s["name_simple"] as? String) ?? "Surah \(num)",
                    nameArabic: (s["name_arabic"] as? String) ?? "",
                    translatedName: (s["translated_name"] as? String) ?? "",
                    versesCount: (s["verses_count"] as? Int) ?? 0,
                    revelationPlace: rawPlace
                )
            }
            let offSet = QuranOfflineVault.shared.offlineSurahNumbers(reciter: rec)
            let offMb = QuranOfflineVault.shared.offlineAudioUsedMB()
            let vRes = needVerses ? QuranOfflineVault.shared.surahVersesPayload(surah: curSurah) : nil
            await MainActor.run {
                if !parsedSurahs.isEmpty { self.surahs = parsedSurahs }
                self.offlineSurahs = offSet
                self.offlineMB = offMb
                if let vRes { self.applySurahPayload(vRes, surahNum: curSurah) }
            }
        }
    }

    private func loadHabits() {
        let h = PhoneMusicVault.shared.habitsStatsJSON()
        streakDays = (h["streak_days"] as? Int) ?? 0
        dailyGoal = (h["daily_goal"] as? Int) ?? 10
        if let td = h["today"] as? [String: Any] {
            todayVerses = (td["verses"] as? Int) ?? 0
        }
    }

    private func refreshOfflineBadges() {
        let rec = selectedReciter
        Task.detached(priority: .utility) {
            let offSet = QuranOfflineVault.shared.offlineSurahNumbers(reciter: rec)
            let offMb = QuranOfflineVault.shared.offlineAudioUsedMB()
            await MainActor.run {
                if self.selectedReciter == rec {
                    self.offlineSurahs = offSet
                    self.offlineMB = offMb
                }
            }
        }
    }

    private func openSurahForReading(_ num: Int) {
        selectedSurah = max(1, min(114, num))
        QuranOfflineVault.shared.saveLastRead(surah: selectedSurah, reciter: selectedReciter)
        loadSurahOffline(selectedSurah)
        pane = .read
    }

    private func applySurahPayload(_ res: [String: Any], surahNum num: Int) {
        surahNameSimple = (res["name_simple"] as? String) ?? "Surah \(num)"
        surahNameArabic = (res["name_arabic"] as? String) ?? ""
        surahPlace = ((res["revelation_place"] as? String) ?? "makkah").capitalized
        if let vArr = res["verses"] as? [[String: Any]] {
            verses = vArr.map { v in
                let n = (v["number"] as? Int) ?? 0
                let key = (v["verse_key"] as? String) ?? "\(num):\(n)"
                return NativeAyahItem(
                    id: key,
                    number: n,
                    arabic: (v["arabic"] as? String) ?? "",
                    translation: (v["translation"] as? String) ?? ""
                )
            }
        }
    }

    private func loadSurahOffline(_ num: Int) {
        let res = QuranOfflineVault.shared.surahVersesPayload(surah: num)
        applySurahPayload(res, surahNum: num)
    }

    private func playAndOpenSurah(_ num: Int) {
        openSurahForReading(num)
        let recKey = selectedReciter
        let needsDownload = !offlineSurahs.contains(num)
        if needsDownload { downloadingSurahs.insert(num) }
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(
                path: "/api/quran/import",
                body: ["surah": num, "reciter": recKey, "target": store.spkOutputTarget]
            )
            downloadingSurahs.remove(num)
            refreshOfflineBadges()
            if let lyr = res["lyrics"] as? [String: Any], let lines = lyr["lines"] as? [[String: Any]] {
                var map: [String: Double] = [:]
                for ln in lines {
                    if let vk = ln["verse_key"] as? String, let t = (ln["t"] as? NSNumber)?.doubleValue {
                        map[vk] = t
                    }
                }
                verseTimes = map
            }
            if let note = res["note"] as? String, !note.isEmpty {
                store.showToast(note)
            } else if let detail = res["detail"] as? String, !detail.isEmpty {
                store.showToast(detail)
            }
            loadHabits()
            await store.refreshStatusNow()
        }
    }

    private func downloadSingleSurah(_ num: Int) {
        let recKey = selectedReciter
        let rec = QuranReciterOption.all.first(where: { $0.id == recKey }) ?? QuranReciterOption.all[0]
        downloadingSurahs.insert(num)
        Task {
            let saved = await QuranOfflineVault.shared.downloadSurahAudio(surah: num, reciter: rec)
            downloadingSurahs.remove(num)
            refreshOfflineBadges()
            if saved != nil {
                CharmHaptics.shared.success()
                let name = surahs.first(where: { $0.id == num })?.nameSimple ?? "Surah \(num)"
                store.showToast("Saved \(name) for offline listening")
            } else {
                CharmHaptics.shared.error()
                store.showToast("Connect to Wi-Fi or 5G once to download Surah \(num)")
            }
        }
    }

    private func downloadSurahPack(_ ids: [Int], label: String) {
        guard batchDownloadLabel == nil else { return }
        let recKey = selectedReciter
        let rec = QuranReciterOption.all.first(where: { $0.id == recKey }) ?? QuranReciterOption.all[0]
        let todo = ids.filter { !QuranOfflineVault.shared.hasOfflineAudio(surah: $0, reciter: rec.id) }
        guard !todo.isEmpty else {
            store.showToast("\(label) is already saved offline!")
            return
        }
        Task {
            var okCount = 0
            for (idx, sNum) in todo.enumerated() {
                batchDownloadLabel = "Downloading \(label): \(idx + 1) of \(todo.count)…"
                downloadingSurahs.insert(sNum)
                if await QuranOfflineVault.shared.downloadSurahAudio(surah: sNum, reciter: rec) != nil {
                    okCount += 1
                }
                downloadingSurahs.remove(sNum)
                refreshOfflineBadges()
            }
            batchDownloadLabel = nil
            if okCount == todo.count {
                CharmHaptics.shared.success()
                store.showToast("Saved \(okCount) Surahs for offline listening")
            } else if okCount > 0 {
                store.showToast("Saved \(okCount) of \(todo.count) Surahs offline")
            } else {
                CharmHaptics.shared.error()
                store.showToast("Connect to internet once to download \(label)")
            }
        }
    }

    private func importOfflineSurahAudio(url: URL) {
        let surahNum = selectedSurah
        let rec = selectedReciter
        let sName = surahNameSimple
        Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let saved = QuranOfflineVault.shared.importCustomSurahAudio(from: url, surah: surahNum, reciter: rec) != nil
            await MainActor.run {
                if saved {
                    CharmHaptics.shared.success()
                    self.refreshOfflineBadges()
                    self.store.showToast("Imported offline audio for \(sName)")
                } else {
                    CharmHaptics.shared.error()
                    self.store.showToast("Could not import that audio file")
                }
            }
        }
    }

    private func computeActiveVerseKey() -> String? {
        guard store.spkPlaying, !verseTimes.isEmpty, store.spkTrackId.hasPrefix("q_\(selectedSurah)_") else { return nil }
        let now = store.interpolatedElapsedS + 0.2
        var bestKey: String? = nil
        var bestT: Double = -1
        for (k, t) in verseTimes {
            if t <= now && t > bestT {
                bestT = t
                bestKey = k
            }
        }
        return bestKey
    }

    private func bookmarkLabel(for vk: String) -> String {
        let parts = vk.split(separator: ":")
        guard let s = Int(parts.first ?? "") else { return vk }
        let name = surahs.first(where: { $0.id == s })?.nameSimple ?? "Surah \(s)"
        return "\(name) \(vk)"
    }

    private func formatTime(_ sec: Double) -> String {
        let total = max(0, Int(floor(sec)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func reloadStations() {
        let raw = PhoneMusicVault.shared.allRadioStations()
        stations = raw.compactMap { s in
            guard let id = s["id"] as? String else { return nil }
            return NativeRadioItem(
                id: id,
                name: (s["name"] as? String) ?? id,
                subtitle: (s["subtitle"] as? String) ?? "",
                category: (s["category"] as? String) ?? "custom",
                url: (s["url"] as? String) ?? "",
                fav: (s["fav"] as? Bool) ?? false,
                isCustom: (s["is_custom"] as? Bool) ?? false
            )
        }
    }
}
