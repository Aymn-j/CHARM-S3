import SwiftUI

struct DarkroomView: View {
    @Bindable var store: CharmStore
    @Binding var showControlCenter: Bool

    var body: some View {
        ZStack {
            LiquidBackdrop()

            ScrollView {
                VStack(spacing: 14) {
                    // Main Photo Preview Canvas
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.black.opacity(0.65))
                            .aspectRatio(4.0 / 3.0, contentMode: .fit)

                        if store.isLoadingPhoto {
                            ProgressView("Loading 3.15 MP photo…")
                                .tint(.cyan)
                        } else if let img = store.renderedImage ?? store.loadedOrigImage {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 36))
                                    .foregroundStyle(.white.opacity(0.35))
                                Text("No photos on ESP32 yet")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.65))
                                Text("Snap a 3.15 MP photo from the Camera tab.")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }
                    .liquidGlassCard(cornerRadius: 22)

                    // Action Bar: Save to Photos + Native ShareLink + Delete
                    if let name = store.selectedPhotoName {
                        HStack(spacing: 8) {
                            Button {
                                Task { await store.saveCurrentDarkroomToPhotos() }
                            } label: {
                                Label("Save to Photos", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(prominent: true))

                            if let img = store.renderedImage ?? store.loadedOrigImage {
                                ShareLink(
                                    item: Image(uiImage: img),
                                    preview: SharePreview(name, image: Image(uiImage: img))
                                ) {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .buttonStyle(LiquidGlassPillButtonStyle(tint: .cyan))
                            }

                            Button {
                                Task { await store.deletePhoto(name) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(tint: .red))
                        }
                    }

                    // Film Presets Strip (Off-Main-Thread Metal GPU CoreImage)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("METAL GPU FILM LOOKS")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            Button("Reset") {
                                store.darkroomEdit = DarkroomAdjustments()
                                store.reapplyDarkroom()
                            }
                            .font(.caption.weight(.semibold))
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(DarkroomPreset.allCases) { p in
                                    Button {
                                        store.darkroomEdit.preset = p
                                        store.reapplyDarkroom()
                                    } label: {
                                        Text(p.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(
                                                store.darkroomEdit.preset == p
                                                    ? Color.cyan.opacity(0.28)
                                                    : Color.white.opacity(0.08),
                                                in: Capsule()
                                            )
                                            .overlay(
                                                Capsule().strokeBorder(
                                                    store.darkroomEdit.preset == p ? Color.cyan : Color.white.opacity(0.15),
                                                    lineWidth: 1
                                                )
                                            )
                                    }
                                    .foregroundStyle(.white)
                                }
                            }
                        }

                        sliderRow("Exposure", value: $store.darkroomEdit.exposure, range: -2.0...2.0, fmt: "%+.2f EV")
                        sliderRow("Contrast", value: $store.darkroomEdit.contrast, range: 0.6...1.6, fmt: "%.2fx")
                        sliderRow("Saturation", value: $store.darkroomEdit.saturation, range: 0.0...2.0, fmt: "%.2fx")
                        sliderRow("Warmth", value: $store.darkroomEdit.warmth, range: -1.0...1.0, fmt: "%+.2f")
                        sliderRow("Vignette", value: $store.darkroomEdit.vignette, range: 0.0...1.5, fmt: "%.2f")
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)

                    // Saved Photos Vault Grid with Real Thumbnails
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("ESP32 FLASH VAULT (\(store.photos.count))")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            Button {
                                Task { await store.refreshGallery() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption)
                            }
                        }

                        if store.photos.isEmpty {
                            Text("Photos stored in onboard 9 MB Flash (or MicroSD when inserted) appear here.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.5))
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                                ForEach(store.photos) { ph in
                                    Button {
                                        Task { await store.selectPhoto(ph.name) }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.black.opacity(0.45))
                                                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                                                if let url = store.photoThumbnailURL(name: ph.name) {
                                                    AsyncImage(url: url) { phase in
                                                        if let image = phase.image {
                                                            image
                                                                .resizable()
                                                                .scaledToFill()
                                                        } else {
                                                            Image(systemName: "photo")
                                                                .foregroundStyle(.white.opacity(0.25))
                                                        }
                                                    }
                                                }
                                            }
                                            .aspectRatio(4.0 / 3.0, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                            Text(ph.name)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .lineLimit(1)
                                            Text("\(ph.size / 1024) KB")
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundStyle(.white.opacity(0.55))
                                        }
                                        .padding(7)
                                        .background(
                                            store.selectedPhotoName == ph.name
                                                ? Color.cyan.opacity(0.24)
                                                : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(
                                                    store.selectedPhotoName == ph.name ? Color.cyan : Color.white.opacity(0.12),
                                                    lineWidth: 1
                                                )
                                        )
                                    }
                                    .foregroundStyle(.white)
                                }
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
        .navigationTitle("Darkroom")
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
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, fmt: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Spacer()
                Text(String(format: fmt, value.wrappedValue))
                    .font(.caption.monospaced())
                    .foregroundStyle(.cyan)
            }
            Slider(value: value, in: range)
                .tint(.cyan)
                .onChange(of: value.wrappedValue) { _, _ in
                    store.reapplyDarkroom()
                }
        }
    }
}
