import SwiftUI
import UniformTypeIdentifiers

struct AudioLectureView: View {
    @Bindable var store: CharmStore
    @Binding var showControlCenter: Bool

    @State private var showMp3Importer = false

    var body: some View {
        let lec = store.status?.lecture
        let isRec = lec?.recording == true

        ZStack {
            LiquidBackdrop()

            ScrollView {
                VStack(spacing: 14) {
                    // ESP32 PDM Mic-Only Lecture Recorder Card (+36 dB Voice AGC)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("ESP32 MIC-ONLY LECTURE", systemImage: "mic.circle.fill")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Text(isRec ? String(format: "REC %.1fs · %d KB", lec?.elapsedS ?? 0, (lec?.bytes ?? 0) / 1024) : "16kHz +36dB AGC")
                                .font(.caption2.monospaced().bold())
                                .foregroundStyle(isRec ? .red : .mint)
                        }

                        TextField("Lecture Note Title", text: $store.lectureTitle)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.14)))

                        // Calibrated -66 dB .. -6 dBFS VU Meter Bar
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.10))
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [.green, .cyan, .orange, .red],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: max(6, geo.size.width * CGFloat(min(100, lec?.rmsPct ?? 0)) / 100.0))
                                        .animation(.easeOut(duration: 0.14), value: lec?.rmsPct ?? 0)
                                }
                            }
                            .frame(height: 12)

                            HStack {
                                Text(isRec ? "Voice RMS: \(Int(lec?.rmsPct ?? 0))%" : "Standby (tap Start Rec to monitor mic)")
                                Spacer()
                                Text(String(format: "Peak: %.1f dBFS", lec?.peakDb ?? -66))
                            }
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.55))
                        }

                        Button {
                            Task { await store.toggleLectureRecording() }
                        } label: {
                            Label(
                                isRec ? "Stop & Save WAV to ESP32" : "Start Mic-Only Recording",
                                systemImage: isRec ? "stop.circle.fill" : "record.circle"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(LiquidGlassPillButtonStyle(prominent: !isRec, tint: isRec ? .red : .cyan))
                        .disabled(!store.isConnected || store.busyLecture)
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)

                    // Saved Lectures Vault
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("SAVED LECTURES (\(store.lectures.count))")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Button {
                                Task { await store.refreshLectures() }
                            } label: {
                                Image(systemName: "arrow.clockwise").font(.caption)
                            }
                        }

                        if store.lectures.isEmpty {
                            Text("Tap Start Mic-Only Recording above to capture crystal-clear 16kHz voice WAV notes straight to ESP32 Flash (or MicroSD).")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.55))
                        } else {
                            ForEach(store.lectures) { item in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Text(String(format: "%.1fs · %d KB · 16kHz WAV", item.durationS, item.bytes / 1024))
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                    Spacer()
                                    Button {
                                        Task { await store.playLectureOnPhone(item) }
                                    } label: {
                                        Image(systemName: store.playingPhoneLectureId == item.id ? "stop.fill" : "iphone")
                                            .font(.caption)
                                            .padding(8)
                                            .background(.white.opacity(0.10), in: Circle())
                                    }
                                    Button {
                                        Task { await store.playLectureOnESP(item) }
                                    } label: {
                                        Image(systemName: "hifispeaker.fill")
                                            .font(.caption)
                                            .padding(8)
                                            .background(.cyan.opacity(0.22), in: Circle())
                                    }
                                    Button(role: .destructive) {
                                        Task { await store.deleteLecture(item) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .padding(8)
                                            .background(.red.opacity(0.18), in: Circle())
                                    }
                                }
                                .padding(10)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)

                    // Offline ESP32 MP3 Upload & Speaker Player
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("OFFLINE ESP32 MP3 (\(store.offlineTracks.count))", systemImage: "music.note.list")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Button {
                                showMp3Importer = true
                            } label: {
                                Label(store.uploadingMusic ? "Uploading…" : "Upload MP3", systemImage: "plus.circle.fill")
                                    .font(.caption.bold())
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(tint: .cyan))
                            .disabled(!store.isConnected || store.uploadingMusic)
                        }

                        // Master Speaker Volume + Stop
                        HStack(spacing: 10) {
                            Image(systemName: "hifispeaker.fill").font(.caption).foregroundStyle(.cyan)
                            Slider(value: $store.speakerVolume, in: 0...100, step: 1) { editing in
                                if !editing {
                                    Task { await store.setSpeakerVolume(Int(store.speakerVolume)) }
                                }
                            }
                            .tint(.cyan)
                            Text("\(Int(store.speakerVolume))%").font(.caption.monospaced())
                        }

                        if store.status?.speaker?.playing == true {
                            HStack {
                                Text("Playing: \(store.status?.speaker?.title ?? "Audio")")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Button("Stop") {
                                    Task { await store.stopSpeaker() }
                                }
                                .buttonStyle(LiquidGlassPillButtonStyle(tint: .red))
                            }
                        }

                        if store.offlineTracks.isEmpty {
                            Text("Upload any .mp3 from iPhone Files straight to ESP32 Flash (or MicroSD) and play offline with zero laptop.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.5))
                        } else {
                            ForEach(store.offlineTracks) { tr in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tr.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text("\(tr.bytes / 1024) KB · MP3 Offline").font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.55))
                                    }
                                    Spacer()
                                    Button {
                                        Task { await store.playOfflineTrack(tr) }
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .font(.caption)
                                            .padding(8)
                                            .background(.cyan.opacity(0.24), in: Circle())
                                    }
                                    Button(role: .destructive) {
                                        Task { await store.deleteOfflineTrack(tr) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .padding(8)
                                            .background(.red.opacity(0.18), in: Circle())
                                    }
                                }
                                .padding(10)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .navigationTitle("Audio & Mic")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showMp3Importer,
            allowedContentTypes: [.mp3],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                Task { await store.uploadMusicFile(from: url) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showControlCenter = true
                } label: {
                    Image(systemName: "slider.horizontal.2.square")
                }
            }
        }
    }
}
