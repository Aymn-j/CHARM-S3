import SwiftUI

@main
struct CHARMS3App: App {
    @State private var store = CharmStore()
    @State private var showControlCenter = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView(store: store, showControlCenter: $showControlCenter)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.376, green: 0.722, blue: 1.0))
                .task {
                    store.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        store.startStream()
                        Task { await store.refreshStatusOnly() }
                    } else if phase == .background {
                        store.stopStream()
                    }
                }
        }
    }
}

struct RootTabView: View {
    @Bindable var store: CharmStore
    @Binding var showControlCenter: Bool

    var body: some View {
        ZStack(alignment: .top) {
            TabView {
                NavigationStack {
                    ViewfinderView(store: store, showControlCenter: $showControlCenter)
                }
                .tabItem {
                    Label("Camera", systemImage: "camera.aperture")
                }

                NavigationStack {
                    DarkroomView(store: store, showControlCenter: $showControlCenter)
                }
                .tabItem {
                    Label("Darkroom", systemImage: "slider.horizontal.3")
                }
                .badge(store.photos.count)

                NavigationStack {
                    AudioLectureView(store: store, showControlCenter: $showControlCenter)
                }
                .tabItem {
                    Label("Audio", systemImage: "waveform.circle")
                }

                NavigationStack {
                    QuranRadioView(store: store, showControlCenter: $showControlCenter)
                }
                .tabItem {
                    Label("Quran", systemImage: "book.pages")
                }
            }

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .liquidGlassCard(cornerRadius: 999, tint: .green)
                    .padding(.top, 56)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: store.toastMessage)
        .sheet(isPresented: $showControlCenter) {
            ControlCenterSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("CHARM-S3", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}
