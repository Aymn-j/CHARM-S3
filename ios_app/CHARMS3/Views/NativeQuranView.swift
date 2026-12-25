import SwiftUI
import UIKit

private struct NativeSurahItem: Identifiable, Equatable {
    let id: Int
    let nameSimple: String
    let nameArabic: String
    let translatedName: String
    let versesCount: Int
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

/// 100% Native iOS 26 Liquid Glass Quran Companion & 24/7 Live Radio (§4.1.3).
/// Uses verified Uthmani script directly from quran.com, live synced ayah highlight
/// with auto-follow & tap-to-seek, daily reading habit ring, and 24/7 radio stations
/// respecting the user's chosen speaker (iPhone or Puck).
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
        SunnahShortcut(id: 18, label: "Al-Kahf", badge: "Friday Sunnah"),
        SunnahShortcut(id: 67, label: "Al-Mulk", badge: "Night Protection"),
        SunnahShortcut(id: 36, label: "Ya-Sin", badge: "Heart of Quran"),
        SunnahShortcut(id: 55, label: "Ar-Rahman", badge: "Mercy & Peace"),
        SunnahShortcut(id: 1, label: "Al-Fatihah", badge: "Opening"),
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
    @State private var selectedReciter: String = "alafasy"
    @State private var selectedSurah: Int = 18
    @State private var surahNameSimple: String = "Al-Kahf"
    @State private var surahNameArabic: String = "الكهف"
    @State private var verses: [NativeAyahItem] = []
    @State private var loadingSurah: Bool = false
    @State private var showTranslation: Bool = true
    @State private var autoFollow: Bool = true
    @State private var verseTimes: [String: Double] = [:]
    @State private var streakDays: Int = 0
    @State private var todayVerses: Int = 0
    @State private var dailyGoal: Int = 10
    @State private var stations: [NativeRadioItem] = []
    @State private var radioFilter: String = "all"
    @State private var showAddRadio: Bool = false
    @State private var newStationName: String = ""
    @State private var newStationUrl: String = ""
    @State private var showSettings: Bool = false

    private var filteredSurahs: [NativeSurahItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return surahs }
        return surahs.filter {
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
            loadCatalogAndHabits()
            reloadStations()
        }
        .sheet(isPresented: $showSettings) {
            NativeSettingsView(store: store, currentScreenName: "Quran")
        }
        .sheet(isPresented: $showAddRadio) {
            addStationSheet
        }
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        CharmGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(QuranPane.allCases, id: \.self) { p in
                        let sel = (pane == p)
                        Button {
                            CharmHaptics.shared.selection()
                            pane = p
                            if p == .read && verses.isEmpty { loadSurah(selectedSurah) }
                            if p == .radio { reloadStations() }
                        } label: {
                            Text(p.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(sel ? .white : .white.opacity(0.66))
                                .padding(.horizontal, 13)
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

                // Compact output route badge
                Button {
                    CharmHaptics.shared.medium()
                    let next = store.spkOutputTarget == "esp" ? "iphone" : "esp"
                    Task { await store.setOutputTarget(next) }
                } label: {
                    Image(systemName: store.spkOutputTarget == "esp" ? "hifispeaker.fill" : "iphone")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(store.spkOutputTarget == "esp" ? .green : .white)
                        .frame(width: 40, height: 40)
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

    // MARK: - Quran Home
    private var homeBody: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Daily Habits Ring Card
                HStack(spacing: 16) {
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
                    .frame(width: 58, height: 58)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Daily Recitation")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("\(todayVerses) of \(dailyGoal) verses today · \(streakDays)-day streak")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer()
                }
                .padding(16)
                .charmRectGlass(cornerRadius: 24)

                // Sunnah Quick Shortcuts (2x3 Grid)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quick Sunnah Shortcuts")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 4)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(shortcuts) { sc in
                            Button {
                                CharmHaptics.shared.medium()
                                playAndOpenSurah(sc.id)
                            } label: {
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
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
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
                        TextField("Search Surah", text: $searchText)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .textInputAutocapitalization(.never)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .charmCapsuleGlass()
                }

                // 114-Surah Catalog List
                LazyVStack(spacing: 6) {
                    ForEach(filteredSurahs) { s in
                        HStack(spacing: 12) {
                            Text("\(s.id)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.08), in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.nameSimple)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("\(s.translatedName) · \(s.versesCount) verses")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.58))
                            }

                            Spacer()

                            Text(s.nameArabic)
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.92))

                            Button {
                                CharmHaptics.shared.medium()
                                playAndOpenSurah(s.id)
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .charmCircleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.32), interactive: true)
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            CharmHaptics.shared.light()
                            selectedSurah = s.id
                            pane = .read
                            loadSurah(s.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 118)
        }
    }

    // MARK: - Mushaf Reader (Synced Uthmani Script)
    private var mushafBody: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { _ in
            let activeKey = computeActiveVerseKey()
            VStack(spacing: 0) {
                // Surah Header + Controls
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(selectedSurah). \(surahNameSimple)")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(surahNameArabic)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    Spacer()

                    Button {
                        CharmHaptics.shared.selection()
                        showTranslation.toggle()
                    } label: {
                        Text("En")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .charmCircleGlass(
                                tint: showTranslation ? Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.36) : nil,
                                interactive: true
                            )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    Button {
                        CharmHaptics.shared.medium()
                        playAndOpenSurah(selectedSurah)
                    } label: {
                        Label("Recite", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .charmCapsuleGlass(tint: Color(red: 0.18, green: 0.72, blue: 0.58).opacity(0.42), interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                if loadingSurah {
                    Spacer()
                    ProgressView("Loading Uthmani Script…").tint(.white)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                if selectedSurah != 1 && selectedSurah != 9 {
                                    Text("بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ")
                                        .font(.title2)
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(.vertical, 8)
                                }

                                ForEach(verses) { v in
                                    let isCur = (v.id == activeKey)
                                    VStack(alignment: .trailing, spacing: 8) {
                                        HStack {
                                            Text(v.id)
                                                .font(.caption2.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(isCur ? Color(red: 0.30, green: 0.90, blue: 0.68) : .white.opacity(0.45))
                                            Spacer()
                                        }
                                        Text(v.arabic)
                                            .font(.system(size: 24, weight: .regular))
                                            .multilineTextAlignment(.trailing)
                                            .lineSpacing(10)
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity, alignment: .trailing)

                                        if showTranslation && !v.translation.isEmpty {
                                            Text(v.translation)
                                                .font(.subheadline)
                                                .multilineTextAlignment(.leading)
                                                .foregroundStyle(.white.opacity(0.72))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(14)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(isCur ? Color(red: 0.16, green: 0.62, blue: 0.48).opacity(0.24) : Color.white.opacity(0.04))
                                    )
                                    .overlay {
                                        if isCur {
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .strokeBorder(Color(red: 0.24, green: 0.85, blue: 0.64).opacity(0.65), lineWidth: 1)
                                        }
                                    }
                                    .id(v.id)
                                    .onTapGesture {
                                        if let targetT = verseTimes[v.id] {
                                            CharmHaptics.shared.selection()
                                            Task { await store.seek(to: targetT) }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 120)
                        }
                        .onChange(of: activeKey) { _, nextKey in
                            if autoFollow, let k = nextKey {
                                withAnimation(.easeInOut(duration: 0.35)) {
                                    proxy.scrollTo(k, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 24/7 Live Radio
    private var radioBody: some View {
        ScrollView {
            VStack(spacing: 14) {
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
            .padding(.bottom, 118)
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

    // MARK: - Data Loading
    private func loadCatalogAndHabits() {
        let h = PhoneMusicVault.shared.habitsStatsJSON()
        streakDays = (h["streak_days"] as? Int) ?? 0
        dailyGoal = (h["daily_goal"] as? Int) ?? 10
        if let td = h["today"] as? [String: Any] {
            todayVerses = (td["verses"] as? Int) ?? 0
        }
        if !surahs.isEmpty { return }
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(method: "GET", path: "/api/quran/catalog", body: [:])
            if let arr = res["surahs"] as? [[String: Any]] {
                surahs = arr.compactMap { s in
                    guard let num = s["number"] as? Int else { return nil }
                    return NativeSurahItem(
                        id: num,
                        nameSimple: (s["name_simple"] as? String) ?? "Surah \(num)",
                        nameArabic: (s["name_arabic"] as? String) ?? "",
                        translatedName: (s["translated_name"] as? String) ?? "",
                        versesCount: (s["verses_count"] as? Int) ?? 0
                    )
                }
            }
        }
    }

    private func loadSurah(_ num: Int) {
        loadingSurah = true
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(method: "GET", path: "/api/quran/surah/\(num)", body: [:])
            surahNameSimple = (res["name_simple"] as? String) ?? "Surah \(num)"
            surahNameArabic = (res["name_arabic"] as? String) ?? ""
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
            loadingSurah = false
        }
    }

    private func playAndOpenSurah(_ num: Int) {
        selectedSurah = num
        pane = .read
        loadSurah(num)
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(
                path: "/api/quran/import",
                body: ["surah": num, "reciter": selectedReciter, "target": store.spkOutputTarget]
            )
            if let lyr = res["lyrics"] as? [String: Any], let lines = lyr["lines"] as? [[String: Any]] {
                var map: [String: Double] = [:]
                for ln in lines {
                    if let vk = ln["verse_key"] as? String, let t = (ln["t"] as? NSNumber)?.doubleValue {
                        map[vk] = t
                    }
                }
                verseTimes = map
            }
            loadCatalogAndHabits()
            await store.refreshStatusNow()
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
