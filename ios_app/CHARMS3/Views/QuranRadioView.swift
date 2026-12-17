import SwiftUI

struct QuranRadioView: View {
    @Bindable var store: CharmStore
    @Binding var showControlCenter: Bool

    @State private var segment = 0 // 0 = Live Radio, 1 = Calm Mushaf

    private let sunnahShortcuts: [(Int, String, String)] = [
        (18, "Al-Kahf", "Friday Sunnah"),
        (67, "Al-Mulk", "Night Protection"),
        (36, "Ya-Sin", "Heart of Quran"),
        (55, "Ar-Rahman", "Mercy & Peace"),
        (1, "Al-Fatihah", "Opening"),
        (112, "Al-Ikhlas", "Quick Recite")
    ]

    private var currentSurahName: String {
        store.allSurahs.first(where: { $0.number == store.selectedSurah })?.nameSimple ?? "Surah \(store.selectedSurah)"
    }

    var body: some View {
        ZStack {
            LiquidBackdrop()

            ScrollView {
                VStack(spacing: 14) {
                    // Quranly Companion Habit Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("QURANLY COMPANION", systemImage: "moon.stars.fill")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Label("\(store.streakDays)d Streak", systemImage: "flame.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.orange.opacity(0.18), in: Capsule())
                        }

                        HStack(alignment: .firstTextBaseline) {
                            Text("\(store.todayVerses)")
                                .font(.title.bold().monospacedDigit())
                            Text("/ \(store.dailyGoal) verses today")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Button("+1") { store.todayVerses += 1 }
                                .buttonStyle(LiquidGlassPillButtonStyle())
                            Button("+5") { store.todayVerses += 5 }
                                .buttonStyle(LiquidGlassPillButtonStyle(tint: .green))
                        }

                        ProgressView(value: min(1.0, Double(store.todayVerses) / Double(max(1, store.dailyGoal))))
                            .tint(.mint)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(sunnahShortcuts, id: \.0) { num, title, sub in
                                Button {
                                    segment = 1
                                    Task {
                                        await store.loadSurah(num)
                                        await store.playSelectedSurahOnESP(surah: num, name: title)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title).font(.caption.bold()).lineLimit(1)
                                        Text(sub).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10)))
                                }
                                .foregroundStyle(.white)
                            }
                        }
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)

                    // Segment Switcher: Live Radio vs Calm Mushaf
                    Picker("Mode", selection: $segment) {
                        Text("Live Radio (\(store.radioPresets.count))").tag(0)
                        Text("Calm Mushaf").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if segment == 0 {
                        // On-Air Live Spectrum + Volume
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(store.status?.speaker?.playing == true ? (store.status?.speaker?.title ?? "On Air") : "ESP32 Radio Standby")
                                        .font(.headline)
                                    Text(store.status?.wifiSta == true ? "Streaming direct over Wi-Fi to MAX98357A" : "Join Wi-Fi/Hotspot in Control Center for online radio")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                Spacer()
                                if store.status?.speaker?.playing == true {
                                    Button("Stop") {
                                        Task { await store.stopSpeaker() }
                                    }
                                    .buttonStyle(LiquidGlassPillButtonStyle(tint: .red))
                                }
                            }

                            SpectrumBarsView(bars: store.status?.speaker?.bars ?? Array(repeating: 0, count: 16))
                                .frame(height: 54)

                            HStack {
                                Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(.cyan)
                                Slider(value: $store.speakerVolume, in: 0...100, step: 1) { editing in
                                    if !editing {
                                        Task { await store.setSpeakerVolume(Int(store.speakerVolume)) }
                                    }
                                }
                                .tint(.cyan)
                                Text("\(Int(store.speakerVolume))%").font(.caption.monospaced())
                            }
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 22)

                        // Verified Radio Station Cards
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(store.radioPresets) { st in
                                let active = store.status?.speaker?.playing == true && store.status?.speaker?.title == st.name
                                Button {
                                    Task {
                                        if active { await store.stopSpeaker() }
                                        else { await store.playRadioStation(st) }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(st.cat.uppercased())
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(active ? .mint : .cyan)
                                        Text(st.name)
                                            .font(.subheadline.weight(.semibold))
                                            .multilineTextAlignment(.leading)
                                            .lineLimit(2)
                                        Text(st.sub)
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.55))
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .liquidGlassCard(cornerRadius: 18, tint: active ? .green : nil)
                                }
                                .foregroundStyle(.white)
                            }
                        }
                    } else {
                        // Calm Mushaf Reader + Full 114-Surah & Reciter Pickers
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Picker("Surah", selection: Binding(
                                    get: { store.selectedSurah },
                                    set: { num in Task { await store.loadSurah(num) } }
                                )) {
                                    ForEach(store.allSurahs) { s in
                                        Text("\(s.number). \(s.nameSimple) (\(s.nameArabic))").tag(s.number)
                                    }
                                }
                                .pickerStyle(.menu)
                                Spacer()
                            }

                            HStack {
                                Picker("Reciter", selection: $store.selectedReciter) {
                                    ForEach(QuranReciterOption.all) { r in
                                        Text(r.name).tag(r)
                                    }
                                }
                                .pickerStyle(.menu)
                                Spacer()
                                Button {
                                    Task { await store.playSelectedSurahOnESP(surah: store.selectedSurah, name: currentSurahName) }
                                } label: {
                                    Label("Play on ESP32", systemImage: "hifispeaker.fill")
                                }
                                .buttonStyle(LiquidGlassPillButtonStyle(tint: .mint))
                            }

                            if store.loadingVerses {
                                ProgressView("Loading Uthmani Arabic + English…")
                                    .frame(maxWidth: .infinity)
                                    .padding()
                            } else if store.surahVerses.isEmpty {
                                Button("Load \(currentSurahName) Verses") {
                                    Task { await store.loadSurah(store.selectedSurah) }
                                }
                                .buttonStyle(LiquidGlassPillButtonStyle())
                            } else {
                                ForEach(store.surahVerses) { v in
                                    VStack(alignment: .trailing, spacing: 6) {
                                        Text(v.arabic)
                                            .font(.title3)
                                            .multilineTextAlignment(.trailing)
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                        Text("\(v.verseKey) · \(v.translation)")
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.70))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(12)
                                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        }
                        .padding(14)
                        .liquidGlassCard(cornerRadius: 22)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .navigationTitle("Quran & Radio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showControlCenter = true
                } label: {
                    Image(systemName: "slider.horizontal.2.square")
                }
            }
        }
        .task {
            if store.surahVerses.isEmpty {
                await store.loadSurah(store.selectedSurah)
            }
        }
    }
}

private struct SpectrumBarsView: View {
    let bars: [Int]

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<16, id: \.self) { i in
                let val = i < bars.count ? Double(bars[i]) : 0
                let frac = max(0.08, min(1.0, val / 100.0))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.mint, .cyan, .purple],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(maxWidth: .infinity)
                    .scaleEffect(y: frac, anchor: .bottom)
                    .animation(.easeOut(duration: 0.14), value: frac)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}
