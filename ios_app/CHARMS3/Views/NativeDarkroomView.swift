import SwiftUI
import UIKit

struct NativePhotoRecord: Identifiable, Equatable {
    let id: String
    let createdAt: Int
    let mode: String
    let width: Int
    let height: Int
    let hasLive: Bool
    let durationS: Double
    let editSig: String
    let edit: [String: Any]

    static func == (lhs: NativePhotoRecord, rhs: NativePhotoRecord) -> Bool {
        lhs.id == rhs.id && lhs.createdAt == rhs.createdAt && lhs.hasLive == rhs.hasLive && lhs.editSig == rhs.editSig
    }
}

/// 100% Native iOS 26 Liquid Glass Darkroom & Photo Editor (§4.1.1).
/// Replaces the WebView Darkroom tab with a crisp 3-column Photos-style grid,
/// multi-select delete/share, zoomable detail viewer, hold-for-Original peek,
/// and a real Metal GPU iOS Photos-style editor!
struct NativeDarkroomView: View {
    @ObservedObject var store: CharmNativeStore

    @State private var items: [NativePhotoRecord] = []
    @State private var selecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var activePhotoId: String? = nil
    @State private var showSettings: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var sharePayload: CharmSharePayload? = nil

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(red: 0.024, green: 0.036, blue: 0.072)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if items.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(items) { item in
                                DarkroomGridCell(
                                    item: item,
                                    selecting: selecting,
                                    isSelected: selectedIds.contains(item.id)
                                )
                                .onTapGesture {
                                    handleTap(item)
                                }
                            }
                        }
                        .padding(.horizontal, 3)
                        .padding(.bottom, 110)
                    }
                    .refreshable {
                        reloadPhotos()
                    }
                }
            }

            if selecting && !selectedIds.isEmpty {
                selectionBar
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .charmToastOverlay(store.toastMessage)
        .animation(.spring(duration: 0.28, bounce: 0.22), value: selecting)
        .onAppear { reloadPhotos() }
        .onReceive(NotificationCenter.default.publisher(for: PhonePhotoVault.photosChangedNotification)) { _ in
            reloadPhotos()
        }
        .fullScreenCover(isPresented: Binding(
            get: { activePhotoId != nil },
            set: { if !$0 { activePhotoId = nil; reloadPhotos() } }
        )) {
            if let pid = activePhotoId {
                NativePhotoDetailView(
                    items: items,
                    initialId: pid,
                    onPlayVideo: { vidId in
                        activePhotoId = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            store.onRequestOpenVideoPlayer?(vidId)
                        }
                    },
                    onDeleted: {
                        reloadPhotos()
                    }
                )
            }
        }
        .sheet(isPresented: $showSettings) {
            NativeSettingsView(store: store, currentScreenName: "Darkroom")
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.items)
        }
        .confirmationDialog(
            "Delete \(selectedIds.count) item\(selectedIds.count == 1 ? "" : "s")?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                let idsToDelete = Array(selectedIds)
                selectedIds.removeAll()
                selecting = false
                CharmHaptics.shared.medium()
                Task.detached(priority: .userInitiated) {
                    for id in idsToDelete {
                        _ = PhonePhotoVault.shared.deletePhoto(id: id)
                    }
                    await MainActor.run {
                        reloadPhotos()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        CharmGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Darkroom")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text("\(items.count) \(items.count == 1 ? "capture" : "captures")")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                }

                Spacer()

                if !items.isEmpty {
                    Button {
                        CharmHaptics.shared.selection()
                        selecting.toggle()
                        if !selecting { selectedIds.removeAll() }
                    } label: {
                        Text(selecting ? "Done" : "Select")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .charmCapsuleGlass(
                                tint: selecting ? Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.32) : nil,
                                interactive: true
                            )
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

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
            Text("No Captures Yet")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Photos, videos, and Sentry snapshots from your puck appear right here.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                CharmHaptics.shared.light()
                store.onRequestSwitchTab?("camera")
            } label: {
                Label("Open Camera", systemImage: "camera.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .charmCapsuleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.35), interactive: true)
            }
            .buttonStyle(CharmInteractiveButtonStyle())
            Spacer()
        }
    }

    private var selectionBar: some View {
        CharmGlassContainer(spacing: 12) {
            HStack(spacing: 16) {
                Button {
                    CharmHaptics.shared.light()
                    let ids = Array(selectedIds)
                    Task.detached(priority: .userInitiated) {
                        var urls: [URL] = []
                        for id in ids {
                            if let v = PhonePhotoVault.shared.videoFileURL(id: id) {
                                urls.append(v)
                            } else if let (d, _) = PhonePhotoVault.shared.fileData(id: id, kind: "rendered") {
                                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CHARM_\(id).jpg")
                                try? d.write(to: tmp, options: .atomic)
                                urls.append(tmp)
                            }
                        }
                        if !urls.isEmpty {
                            await MainActor.run {
                                sharePayload = CharmSharePayload(items: urls)
                            }
                        }
                    }
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .charmCapsuleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Spacer()

                Text("\(selectedIds.count) selected")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))

                Spacer()

                Button {
                    CharmHaptics.shared.warning()
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                        .charmCircleGlass(tint: .red.opacity(0.22), interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .charmCapsuleGlass()
        }
    }

    private func handleTap(_ item: NativePhotoRecord) {
        if selecting {
            CharmHaptics.shared.selection()
            if selectedIds.contains(item.id) { selectedIds.remove(item.id) }
            else { selectedIds.insert(item.id) }
        } else {
            CharmHaptics.shared.light()
            if item.hasLive {
                store.onRequestOpenVideoPlayer?(item.id)
            } else {
                activePhotoId = item.id
            }
        }
    }

    private func reloadPhotos() {
        let raw = PhonePhotoVault.shared.listPhotos()
        items = raw.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            let meta = r["meta"] as? [String: Any]
            let dur = (meta?["duration_s"] as? Double) ?? 0.0
            let ed = (r["edit"] as? [String: Any]) ?? PhonePhotoVault.defaultEdit
            let sig = "\(ed["preset"] ?? "")|\(ed["rotate"] ?? 0)|\(ed["exposure"] ?? 0)|\(ed["contrast"] ?? 0)|\(ed["warmth"] ?? 0)|\(ed["saturation"] ?? 0)|\(ed["zoom"] ?? 1)|\(ed["undistort"] ?? 25)"
            return NativePhotoRecord(
                id: id,
                createdAt: (r["created_at"] as? Int) ?? 0,
                mode: (r["mode"] as? String) ?? "photo",
                width: (r["width"] as? Int) ?? 0,
                height: (r["height"] as? Int) ?? 0,
                hasLive: (r["has_live"] as? Bool) ?? false,
                durationS: dur,
                editSig: sig,
                edit: ed
            )
        }
    }
}

private struct DarkroomGridCell: View {
    let item: NativePhotoRecord
    let selecting: Bool
    let isSelected: Bool

    @State private var thumb: UIImage? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                Color.white.opacity(0.06)
                if let img = thumb {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                }

                if item.hasLive {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(formatDur(item.durationS))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(6)
                } else if item.mode.hasPrefix("sentry") {
                    Image(systemName: "shield.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.orange)
                        .padding(5)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .padding(6)
                }

                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color(red: 0.376, green: 0.722, blue: 1.0) : .white.opacity(0.8))
                        .shadow(radius: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(6)
                }
            }
            .frame(width: geo.size.width, height: geo.size.width)
            .clipped()
            .opacity(selecting && isSelected ? 0.82 : 1.0)
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: "\(item.id)_\(item.editSig)") {
            let pid = item.id
            let img: UIImage? = await Task.detached(priority: .userInitiated) {
                if let (d, _) = PhonePhotoVault.shared.fileData(id: pid, kind: "thumb") {
                    return UIImage(data: d)
                }
                return nil
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run { self.thumb = img }
        }
    }

    private func formatDur(_ s: Double) -> String {
        let total = max(1, Int(s.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Zoomable Photo Detail & iOS Photos-Style Metal Editor
struct NativePhotoDetailView: View {
    let items: [NativePhotoRecord]
    let initialId: String
    var onPlayVideo: (String) -> Void
    var onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss

    private enum EditParam: String, CaseIterable, Identifiable {
        case exposure, contrast, highlights, shadows, warmth, saturation, sharpness, vignette, undistort, zoom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .exposure: return "Exposure"
            case .contrast: return "Contrast"
            case .highlights: return "Highlights"
            case .shadows: return "Shadows"
            case .warmth: return "Warmth"
            case .saturation: return "Color"
            case .sharpness: return "Sharpness"
            case .vignette: return "Vignette"
            case .undistort: return "Face Flatten"
            case .zoom: return "Zoom"
            }
        }
        var icon: String {
            switch self {
            case .exposure: return "sun.max.fill"
            case .contrast: return "circle.lefthalf.filled"
            case .highlights: return "sparkle"
            case .shadows: return "moon.fill"
            case .warmth: return "thermometer.sun.fill"
            case .saturation: return "drop.fill"
            case .sharpness: return "triangle.fill"
            case .vignette: return "camera.aperture"
            case .undistort: return "face.smiling"
            case .zoom: return "plus.magnifyingglass"
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .exposure: return -60...60
            case .contrast: return -50...60
            case .highlights: return -60...40
            case .shadows: return -40...60
            case .warmth: return -60...60
            case .saturation: return -100...60
            case .sharpness: return 0...80
            case .vignette: return 0...60
            case .undistort: return 0...100
            case .zoom: return 1.0...4.0
            }
        }
        var defaultVal: Double {
            switch self {
            case .exposure: return 0
            case .contrast: return 8
            case .highlights: return -16
            case .shadows: return 16
            case .warmth: return 3
            case .saturation: return 8
            case .sharpness: return 28
            case .vignette: return 10
            case .undistort: return 25
            case .zoom: return 1.0
            }
        }
    }

    @State private var currentId: String
    @State private var displayImage: UIImage? = nil
    @State private var origImage: UIImage? = nil
    @State private var peekingOriginal: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var pinchBaseScale: CGFloat = 1.0
    @State private var isEditing: Bool = false
    @State private var editDict: [String: Any] = PhonePhotoVault.defaultEdit
    @State private var activeParam: EditParam = .exposure
    @State private var lookThumbs: [String: UIImage] = [:]
    @State private var savingEdit: Bool = false
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var lookTask: Task<Void, Never>? = nil
    @State private var sharePayload: CharmSharePayload? = nil
    @State private var showDeleteConfirm: Bool = false

    init(items: [NativePhotoRecord], initialId: String, onPlayVideo: @escaping (String) -> Void, onDeleted: @escaping () -> Void) {
        self.items = items
        self.initialId = initialId
        self.onPlayVideo = onPlayVideo
        self.onDeleted = onDeleted
        _currentId = State(initialValue: initialId)
    }

    private var currentRecord: NativePhotoRecord? {
        items.first(where: { $0.id == currentId })
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                // Main Photo Canvas with Pinch Zoom + Double-Tap Zoom + Long-Press Original Peek
                GeometryReader { geo in
                    ZStack {
                        if let img = (peekingOriginal ? origImage : displayImage) ?? displayImage {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .scaleEffect(zoomScale)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .gesture(
                                    MagnificationGesture()
                                        .onChanged { v in
                                            zoomScale = max(1.0, min(4.0, pinchBaseScale * v))
                                        }
                                        .onEnded { _ in
                                            let finalScale: CGFloat = zoomScale < 1.15 ? 1.0 : min(4.0, zoomScale)
                                            pinchBaseScale = finalScale
                                            withAnimation(.spring(duration: 0.25)) {
                                                zoomScale = finalScale
                                            }
                                        }
                                )
                                .onTapGesture(count: 2) {
                                    CharmHaptics.shared.light()
                                    let target: CGFloat = zoomScale > 1.2 ? 1.0 : 2.5
                                    pinchBaseScale = target
                                    withAnimation(.spring(duration: 0.28, bounce: 0.2)) {
                                        zoomScale = target
                                    }
                                }
                                .onLongPressGesture(minimumDuration: 0.22, pressing: { pressing in
                                    if pressing && !peekingOriginal { CharmHaptics.shared.selection() }
                                    peekingOriginal = pressing
                                }, perform: {})
                        } else {
                            ProgressView().tint(.white)
                        }

                        if peekingOriginal {
                            Text("Original")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .charmCapsuleGlass()
                                .frame(maxHeight: .infinity, alignment: .top)
                                .padding(.top, 12)
                                .transition(.opacity)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.16), value: peekingOriginal)

                if isEditing {
                    editorPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    bottomActionBar
                }
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0.2), value: isEditing)
        .onAppear { loadCurrentPhoto() }
        .onDisappear {
            loadTask?.cancel()
            previewTask?.cancel()
            lookTask?.cancel()
        }
        .onChange(of: currentId) { _, _ in
            loadTask?.cancel()
            previewTask?.cancel()
            lookTask?.cancel()
            lookThumbs = [:]
            zoomScale = 1.0
            pinchBaseScale = 1.0
            isEditing = false
            loadCurrentPhoto()
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.items)
        }
        .confirmationDialog("Delete this photo?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                _ = PhonePhotoVault.shared.deletePhoto(id: currentId)
                onDeleted()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        CharmGlassContainer(spacing: 10) {
            HStack {
                Button {
                    CharmHaptics.shared.light()
                    if isEditing {
                        previewTask?.cancel()
                        lookTask?.cancel()
                        isEditing = false
                        loadCurrentPhoto()
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: isEditing ? "xmark" : "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Spacer()

                if isEditing {
                    Button {
                        saveEdits()
                    } label: {
                        Text(savingEdit ? "Saving…" : "Save")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 40)
                            .charmCapsuleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.45), interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                    .disabled(savingEdit)
                } else if let idx = items.firstIndex(where: { $0.id == currentId }), items.count > 1 {
                    HStack(spacing: 12) {
                        Button {
                            if idx > 0 { CharmHaptics.shared.selection(); currentId = items[idx - 1].id }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(idx > 0 ? .white : .white.opacity(0.3))
                                .frame(width: 34, height: 34)
                        }
                        .disabled(idx == 0)

                        Text("\(idx + 1) / \(items.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))

                        Button {
                            if idx + 1 < items.count { CharmHaptics.shared.selection(); currentId = items[idx + 1].id }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(idx + 1 < items.count ? .white : .white.opacity(0.3))
                                .frame(width: 34, height: 34)
                        }
                        .disabled(idx + 1 >= items.count)
                    }
                    .padding(.horizontal, 6)
                    .charmCapsuleGlass()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var bottomActionBar: some View {
        CharmGlassContainer(spacing: 14) {
            HStack(spacing: 16) {
                Button {
                    CharmHaptics.shared.light()
                    let pid = currentId
                    let isVid = currentRecord?.hasLive == true
                    Task.detached(priority: .userInitiated) {
                        var shareURL: URL? = nil
                        if isVid, let v = PhonePhotoVault.shared.videoFileURL(id: pid) {
                            shareURL = v
                        } else if let (d, _) = PhonePhotoVault.shared.fileData(id: pid, kind: "rendered") {
                            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("CHARM_\(pid).jpg")
                            try? d.write(to: tmp, options: .atomic)
                            shareURL = tmp
                        }
                        if let url = shareURL {
                            await MainActor.run {
                                self.sharePayload = CharmSharePayload(items: [url])
                            }
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .charmCircleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Spacer()

                if currentRecord?.hasLive == true {
                    Button {
                        CharmHaptics.shared.medium()
                        onPlayVideo(currentId)
                    } label: {
                        Label("Play Video", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .frame(height: 48)
                            .charmCapsuleGlass(tint: Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.38), interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                } else {
                    Button {
                        CharmHaptics.shared.medium()
                        isEditing = true
                        loadLookPreviews()
                    } label: {
                        Label("Edit", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .frame(height: 48)
                            .charmCapsuleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }

                Spacer()

                Button {
                    CharmHaptics.shared.warning()
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(width: 48, height: 48)
                        .charmCircleGlass(tint: .red.opacity(0.18), interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var editorPanel: some View {
        VStack(spacing: 12) {
            // Film Looks Strip with live 160 px previews
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(NativePresetOption.all) { preset in
                        let isSel = ((editDict["preset"] as? String) ?? "pixel_hdr") == preset.id
                        Button {
                            CharmHaptics.shared.selection()
                            applyPreset(preset.id)
                        } label: {
                            VStack(spacing: 5) {
                                ZStack {
                                    if let img = lookThumbs[preset.id] {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 58, height: 58)
                                            .clipped()
                                    } else {
                                        preset.accentColor.opacity(0.28)
                                            .frame(width: 58, height: 58)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isSel ? Color(red: 0.376, green: 0.722, blue: 1.0) : .white.opacity(0.15), lineWidth: isSel ? 2 : 0.75)
                                }
                                Text(preset.shortTag)
                                    .font(.caption2.weight(isSel ? .bold : .medium))
                                    .foregroundStyle(isSel ? .white : .white.opacity(0.68))
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            // Parameter Icon Dial + Rotate button
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(EditParam.allCases) { param in
                        let isSel = (activeParam == param)
                        Button {
                            CharmHaptics.shared.selection()
                            activeParam = param
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: param.icon)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isSel ? .white : .white.opacity(0.70))
                                    .frame(width: 44, height: 44)
                                    .charmCircleGlass(
                                        tint: isSel ? Color(red: 0.376, green: 0.722, blue: 1.0).opacity(0.40) : nil,
                                        interactive: true
                                    )
                                Text(param.label)
                                    .font(.caption2)
                                    .foregroundStyle(isSel ? .white : .white.opacity(0.60))
                            }
                        }
                    }

                    Button {
                        CharmHaptics.shared.medium()
                        let cur = (editDict["rotate"] as? Int) ?? 0
                        editDict["rotate"] = (cur + 90) % 360
                        scheduleLivePreview()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "rotate.right.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 44, height: 44)
                                .charmCircleGlass(interactive: true)
                            Text("Rotate")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            // Active Parameter Big Tactile Slider
            VStack(spacing: 4) {
                HStack {
                    Text(activeParam.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    let val = paramValue(activeParam)
                    if abs(val - activeParam.defaultVal) > 0.01 {
                        Button("Reset") {
                            CharmHaptics.shared.light()
                            setParamValue(activeParam, value: activeParam.defaultVal)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                    Text(activeParam == .zoom ? String(format: "%.1f×", val) : "\(Int(val.rounded()))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.376, green: 0.722, blue: 1.0))
                }
                CharmGlassSlider(
                    value: Binding(
                        get: { paramValue(activeParam) },
                        set: { setParamValue(activeParam, value: $0) }
                    ),
                    range: activeParam.range,
                    tint: Color(red: 0.376, green: 0.722, blue: 1.0)
                )
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .padding(.top, 12)
        .charmRectGlass(cornerRadius: 28)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private func paramValue(_ p: EditParam) -> Double {
        if let d = editDict[p.rawValue] as? Double { return d }
        if let i = editDict[p.rawValue] as? Int { return Double(i) }
        if let n = editDict[p.rawValue] as? NSNumber { return n.doubleValue }
        return p.defaultVal
    }

    private func setParamValue(_ p: EditParam, value: Double) {
        editDict[p.rawValue] = (p == .zoom) ? value : Int(value.rounded())
        scheduleLivePreview()
    }

    private func applyPreset(_ key: String) {
        editDict["preset"] = key
        if let pDef = PhonePhotoVault.presetsDict[key] {
            for k in ["exposure", "contrast", "highlights", "shadows", "warmth", "saturation", "vignette", "grain", "sharpness"] {
                if let v = pDef[k] { editDict[k] = v }
            }
        }
        scheduleLivePreview()
    }

    private func scheduleLivePreview() {
        previewTask?.cancel()
        let pid = currentId
        let ed = editDict
        previewTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 55_000_000)
            guard !Task.isCancelled else { return }
            if let jpg = PhonePhotoVault.shared.previewPhotoJPEG(id: pid, edit: ed),
               let img = UIImage(data: jpg) {
                await MainActor.run {
                    guard self.currentId == pid && self.isEditing else { return }
                    self.displayImage = img
                }
            }
        }
    }

    private func saveEdits() {
        savingEdit = true
        previewTask?.cancel()
        let pid = currentId
        let ed = editDict
        Task.detached(priority: .userInitiated) {
            _ = PhonePhotoVault.shared.updatePhotoEdit(id: pid, edit: ed)
            await MainActor.run {
                self.savingEdit = false
                self.isEditing = false
                CharmHaptics.shared.success()
                self.loadCurrentPhoto()
            }
        }
    }

    private func loadCurrentPhoto() {
        loadTask?.cancel()
        let pid = currentId
        let fallbackEdit = currentRecord?.edit ?? PhonePhotoVault.defaultEdit
        loadTask = Task.detached(priority: .userInitiated) {
            let freshEdit = (PhonePhotoVault.shared.getPhoto(pid)?["edit"] as? [String: Any]) ?? fallbackEdit
            let rend: UIImage? = PhonePhotoVault.shared.fileData(id: pid, kind: "rendered").flatMap { UIImage(data: $0.0) }
            let aligned: UIImage? = PhonePhotoVault.shared.fileData(id: pid, kind: "raw_aligned").flatMap { UIImage(data: $0.0) }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.currentId == pid else { return }
                self.editDict = freshEdit
                self.displayImage = rend ?? aligned
                self.origImage = aligned ?? rend
            }
        }
    }

    private func loadLookPreviews() {
        lookTask?.cancel()
        let pid = currentId
        lookTask = Task.detached(priority: .utility) {
            let map = PhonePhotoVault.shared.filterPreviewsBase64(id: pid)
            var decoded: [String: UIImage] = [:]
            for (k, b64) in map {
                guard !Task.isCancelled else { return }
                let raw = b64.replacingOccurrences(of: "data:image/jpeg;base64,", with: "")
                if let d = Data(base64Encoded: raw), let img = UIImage(data: d) {
                    decoded[k] = img
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.currentId == pid else { return }
                self.lookThumbs = decoded
            }
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
