import SwiftUI

@main struct BleetApp: App {
    @State private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                .tint(BleetStyle.mint)
                .preferredColorScheme(.dark)
                .onOpenURL { store.deepLink($0) }
                .onChange(of: scenePhase, initial: true) { _, phase in store.active(phase == .active) }
                .observeHinge { store.hingePose = $0 }
        }
    }
}

struct RootView: View {
    @Bindable var store: AppStore
    var body: some View {
        Group {
            if store.snapshot == nil && !store.authenticated {
                WelcomeView(store: store)
            } else {
                NavigationStack(path: $store.navigationPath) {
                    FleetListView(store: store)
                        .navigationDestination(for: String.self) { hostID in
                            HostDetailView(store: store, hostID: hostID)
                        }
                }
            }
        }
        .background(BleetStyle.background)
        .sheet(isPresented: $store.settingsPresented) { ConnectionView(store: store) }
        .sheet(item: $store.pairing) { pairing in PairingView(pairing: pairing, hostName: store.snapshot?.host(id: pairing.hostId)?.name) }
        .fullScreenCover(item: $store.terminalHost) { host in TerminalScreen(store: store, host: host, mode: store.terminalMode) }
    }
}

struct WelcomeView: View {
    @Bindable var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                BleetWordmark().padding(.top, 50)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your fleet.\nWithin reach.").font(.system(size: 42, weight: .medium, design: .rounded))
                    Text("Hardware, workloads and a real terminal. A quiet view into your private machines.").font(.title3).foregroundStyle(.secondary)
                }
                Button { store.settingsPresented = true } label: {
                    Label("Connect your gateway", systemImage: "lock.shield")
                        .frame(maxWidth: .infinity)
                        .padding(10)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                Button { store.exploreDemo() } label: {
                    Label("Explore demo fleet", systemImage: "square.grid.2x2")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("Demo exploration uses bundled example readings. Your gateway stays private over your VPN.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity)
        .background(BleetStyle.background)
    }
}

extension View {
    func card(cornerRadius: CGFloat = 14) -> some View {
        self.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(BleetStyle.hairline, lineWidth: 1)
            }
    }
}

/// One accessible brand label; the nine squares are purely decorative.
struct BleetWordmark: View {
    var compact = false
    @ScaledMetric(relativeTo: .title) private var scale: CGFloat = 1
    private let tones: [Double] = [0.34, 0.58, 0.78, 0.52, 1, 0.68, 0.78, 0.60, 0.92]
    private var em: CGFloat { (compact ? 20 : 42) * scale }
    var body: some View {
        HStack(spacing: em * 0.28) {
            Grid(horizontalSpacing: em * 0.055, verticalSpacing: em * 0.055) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            RoundedRectangle(cornerRadius: em * 0.045)
                                .fill(BleetStyle.mint.opacity(tones[row * 3 + column]))
                                .frame(width: em * 0.25, height: em * 0.25)
                        }
                    }
                }
            }
            .accessibilityHidden(true)
            Text("bleet")
                .font(.system(size: em, weight: .semibold, design: .rounded))
                .tracking(-em * 0.025)
                .foregroundStyle(.primary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bleet")
    }
}

extension View {
    @ViewBuilder
    func observeHinge(_ onChange: @escaping (HingePose) -> Void) -> some View {
        if #available(iOS 27.1, *) {
            self.onHingeChange { _, context in
                let pose: HingePose
                switch context.hinge?.status {
                case .closed: pose = .closed
                case .partiallyOpen: pose = .partiallyOpen
                case .fullyOpen: pose = .fullyOpen
                default: pose = .unknown
                }
                onChange(pose)
            }
        } else {
            self
        }
    }
}
