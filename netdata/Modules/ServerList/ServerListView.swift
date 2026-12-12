//
//  ServerListView.swift
//  netdata
//
//  Created by Arjun Komath on 11/7/20.
//

import SwiftUI
import UIKit
import CloudKit

struct ServerListView: View {
    @EnvironmentObject var serverService: ServerService
    @EnvironmentObject private var notificationRouter: NotificationRouter
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    
    @ObservedObject var userSettings = UserSettings()
    
    @State private var showAddServer = false
    @State private var showWelcome = false
    @State private var showSettings = false
    @State private var selectedServerID: String?
    @StateObject private var nodeStore = NodeSelectionStore()
    // .automatic hides the server list on some wide layouts (e.g. the unfolded iPhone Duo), leaving
    // only "Select a server". Collapsed layouts ignore this and still start on the list.
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    // Backs iOS 17's preferredCompactColumn without exposing an iOS 17-only type as stored state.
    @State private var showsDetailWhenCollapsed = false
    @State private var requestedDetailTab: ServerDetailNavigationView.DetailTab?
    @State private var alertTask: Task<Void, Never>?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var minimumCardWidth: CGFloat = 150

    private let gridSpacing: CGFloat = 12
    private let gridPadding: CGFloat = 16

    private var selectedServer: NDServer? {
        (serverService.favouriteServers + serverService.defaultServers)
            .first { $0.id == selectedServerID }
    }
    
    var body: some View {
        splitView
        .navigationSplitViewStyle(.balanced)
        .task {
            await serverService.refresh()
            
            // show welcome screen
            if !userSettings.HasLaunchedOnce {
                userSettings.HasLaunchedOnce = true
                showWelcome = true
            }
        }
        // Picks up an iCloud sign-in made in Settings while the app was in the background.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !serverService.isCloudEnabled else { return }
            Task { await serverService.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            Task { await serverService.refresh() }
        }
        .onChange(of: notificationRouter.pendingAlert) {
            openPendingAlert()
        }
        // On a cold launch the tapped alert arrives before the servers have loaded.
        .onChange(of: serverService.refreshID) {
            openPendingAlert()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showAddServer) {
            AddServerForm()
        }
        .sheet(isPresented: $showWelcome) {
            WelcomeScreen()
        }
        .confirmationDialog(
            "Delete Server",
            isPresented: $serverService.showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    await serverService.confirmDelete()
                    if selectedServer == nil {
                        selectedServerID = nil
                        showsDetailWhenCollapsed = false
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                serverService.cancelDelete()
            }
        } message: {
            Text("Are you sure you want to delete '\(serverService.serverToDelete?.name ?? "this server")'? This action cannot be undone.")
        }
    }

    private var splitView: some View {
        // Let the system align the columns with the fold's reserved region.
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: Binding(
                get: { showsDetailWhenCollapsed ? .detail : .sidebar },
                set: { showsDetailWhenCollapsed = $0 == .detail }
            )
        ) {
            serverGrid
        } detail: {
            detail
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let server = selectedServer {
            ServerDetailNavigationView(server: server,
                                       nodeSelection: nodeStore.selection(for: server),
                                       requestedTab: $requestedDetailTab)
                .id([server.id, server.url, server.basicAuthBase64])
        } else {
            VStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.largeTitle)
                Text("Select a server")
                    .font(.title2)
                Text("Choose a server to view its charts and alarms.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding()
        }
    }

    private var serverGrid: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    statusMessages

                    if !serverService.favouriteServers.isEmpty {
                        serverSection(title: "Favourites",
                                      systemImage: "star.fill",
                                      servers: serverService.favouriteServers,
                                      width: geometry.size.width)
                    }

                    // Shown even when empty while signed in, since it ends with the Add Server card.
                    if serverService.isCloudEnabled && !isLoadingServers {
                        serverSection(title: "All Servers",
                                      systemImage: "folder.fill",
                                      servers: serverService.defaultServers,
                                      width: geometry.size.width,
                                      showsAddCard: true)
                    }
                }
                .padding(gridPadding)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                nodesPanel(maxListHeight: geometry.size.height * 0.4)
            }
        }
        .modifier(SidebarColumnBackground())
        .modifier(serverListChrome)
    }

    @ViewBuilder
    private func nodesPanel(maxListHeight: CGFloat) -> some View {
        if let server = sidebarNodesServer {
            SidebarNodesPanel(serverName: server.name,
                              selection: nodeStore.selection(for: server),
                              maxListHeight: maxListHeight)
            // A different server starts collapsed.
            .id(server.id)
        }
    }

    /// When collapsed, picking a server pushes its detail over the list, so the detail's own picker is enough.
    private var sidebarNodesServer: NDServer? {
        horizontalSizeClass == .compact ? nil : selectedServer
    }

    private var needsICloudSignIn: Bool {
        !serverService.isCloudEnabled
    }

    @ViewBuilder
    private var statusMessages: some View {
        if needsICloudSignIn {
            ICloudSignInPrompt(
                openSettings: {
                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        openURL(settingsURL)
                    }
                },
                retry: { await serverService.refresh() }
            )
        } else if let error = serverService.mostRecentError {
            // While signed out CloudKit only reports a raw "authenticated account" error,
            // which the sign-in prompt above already explains.
            ErrorMessage(message: error.localizedDescription)
        }
    }

    private func serverSection(title: LocalizedStringKey,
                               systemImage: String,
                               servers: [NDServer],
                               width: CGFloat,
                               showsAddCard: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: gridColumns(for: width), alignment: .leading, spacing: gridSpacing) {
                ForEach(servers) { server in
                    ServerListRow(
                        server: server,
                        presentation: .card(isSelected: isHighlighted(server)) {
                            selectedServerID = server.id
                            showsDetailWhenCollapsed = true
                        }
                    )
                }

                if showsAddCard {
                    AddServerCard { showAddServer = true }
                }
            }
        }
    }

    // Columns are derived from the sidebar's actual width rather than the size class, because
    // the sidebar width varies with the fold state while the size class only flips at the extremes.
    private func gridColumns(for width: CGFloat) -> [GridItem] {
        let availableWidth = width - gridPadding * 2
        let fitsTwoColumns = availableWidth >= minimumCardWidth * 2 + gridSpacing
        let count = dynamicTypeSize.isAccessibilitySize || !fitsTwoColumns ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top), count: count)
    }

    // When collapsed the detail is pushed over the grid, so a lingering highlight would only
    // show after popping back and would look like a stuck selection.
    private func isHighlighted(_ server: NDServer) -> Bool {
        horizontalSizeClass != .compact && server.id == selectedServerID
    }

    private var hasServers: Bool {
        !serverService.favouriteServers.isEmpty || !serverService.defaultServers.isEmpty
    }

    private var isLoadingServers: Bool {
        serverService.isCloudEnabled && serverService.isSynching && !hasServers
    }

    private func openPendingAlert() {
        guard let route = notificationRouter.pendingAlert,
              serverService.isCloudEnabled,
              hasServers || !serverService.isSynching else { return }
        notificationRouter.pendingAlert = nil

        // The same Agent may be saved twice: prefer the one already open, then favourites.
        let allServers = serverService.favouriteServers + serverService.defaultServers
        let servers = allServers.filter { $0.id == selectedServerID } + allServers.filter { $0.id != selectedServerID }

        alertTask?.cancel()
        alertTask = Task {
            var match = AlertServerResolver.match(route, in: servers)
            if match == nil, let live = await AlertServerResolver.matchLive(route, in: servers) {
                match = live.match
                saveServerInfo(live.info, for: live.match.server)
            }
            guard let match, !Task.isCancelled else { return }

            showSettings = false
            showAddServer = false
            showWelcome = false

            nodeStore.selection(for: match.server).select(guid: match.nodeGuid)
            selectedServerID = match.server.id
            showsDetailWhenCollapsed = true
            requestedDetailTab = .alarms
        }
    }

    /// Saves a server's current GUID, so the next alert from it matches without asking every server.
    private func saveServerInfo(_ info: ServerInfo, for server: NDServer) {
        guard let record = server.record else { return }

        var updated = NDServer(id: server.id,
                               name: server.name,
                               description: server.description,
                               url: server.url,
                               serverInfo: info,
                               basicAuthBase64: server.basicAuthBase64,
                               isFavourite: server.isFavourite)
        updated.record = record
        serverService.edit(server: updated)
    }

    private var serverListChrome: ServerListChrome {
        ServerListChrome(
            isLoading: isLoadingServers,
            showSettings: $showSettings,
            refresh: { await serverService.refresh() }
        )
    }
}

private struct ICloudSignInPrompt: View {
    let openSettings: () -> Void
    let retry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Sign in to iCloud to see your servers")
                    .font(.title3.weight(.semibold))

                Text("Netdata stores your servers in iCloud so they stay in sync across all your devices. Sign in with your Apple Account in Settings to view and add servers.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                Button(action: openSettings) {
                    Text("Open Settings")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    Task {
                        isRetrying = true
                        await retry()
                        isRetrying = false
                    }
                } label: {
                    Group {
                        if isRetrying {
                            ProgressView()
                        } else {
                            Text("Try Again")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isRetrying)
            }

            Label {
                Text("Already signed in? If your servers don't appear, quit Netdata and open it again.")
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .frame(maxWidth: .infinity)
    }
}

/// Sized and shaped like a server card so it reads as the next slot in the grid.
private struct AddServerCard: View {
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var minimumCardHeight: CGFloat = 96
    private let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                Spacer(minLength: 0)
                Text("Add Server")
                    .font(.headline)
            }
            .foregroundStyle(Color.accentColor)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: minimumCardHeight, maxHeight: .infinity, alignment: .topLeading)
            .background(cardShape.fill(Color(.secondarySystemGroupedBackground)))
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
    }
}

private struct ServerListChrome: ViewModifier {
    let isLoading: Bool
    @Binding var showSettings: Bool
    let refresh: () async -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                if isLoading {
                    ProgressView("Loading servers…")
                }
            }
            .refreshable {
                await refresh()
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button(action: {
                        showSettings = true
                    }) {
                        HStack {
                            Image(systemName: "gearshape")
                            Text("Settings")
                        }
                    }
                }
            }
            .navigationTitle("My Servers")
    }
}

// The split view's sidebar column has its own background, and on wide layouts part of it sits
// outside the grid. In dark mode that strip shows as a grey bar next to the black grid.
private struct SidebarColumnBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.containerBackground(Color(.systemGroupedBackground), for: .navigation)
        } else {
            content
        }
    }
}
