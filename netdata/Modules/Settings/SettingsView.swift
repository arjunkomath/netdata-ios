//
//  SettingsView.swift
//  netdata
//
//  Created by Arjun Komath on 12/7/20.
//

import SwiftUI
import StoreKit
import FirebaseAuth
import AlertToast

struct SettingsView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.requestReview) var requestReview
    @Environment(\.scenePhase) var scenePhase
    
    @EnvironmentObject var serverService: ServerService
    @EnvironmentObject var userService: UserService
    
    @ObservedObject var userSettings = UserSettings()
    
    @State private var showPushPermissionAlert = false
    @State private var hasPushPermission = false
    @State private var alertNotifications = false
    @State private var showToast = false
    @State private var toastTitle = ""
    @State private var toastSubtitle: String?
    @State private var toastIsError = false
    @State private var showRotateApiKeyAlert = false
    @State private var isSendingTestNotification = false

    private var versionNumber: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? NSLocalizedString("Error", comment: "")
    }
    
    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? NSLocalizedString("Error", comment: "")
    }
    
    @ViewBuilder
    private func makeRow(image: String,
                         text: LocalizedStringKey,
                         link: URL? = nil,
                         color: Color? = .primary) -> some View {
        if let link = link {
            Link(destination: link) {
                Label(text, systemImage: image)
                    .foregroundColor(.accentColor)
            }
        } else {
            Label(text, systemImage: image)
                .foregroundColor(color)
        }
    }
    
    @ViewBuilder
    private func makeDetailRow(image: String,
                               text: LocalizedStringKey,
                               detail: String,
                               color: Color? = .primary) -> some View {
        HStack {
            Label(text, systemImage: image)
                .foregroundColor(color)
            
            Spacer()
            Text(detail)
                .foregroundColor(.gray)
                .font(.callout)
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                Section(header: Text("Experience")) {
                    ColorPicker(selection: $userSettings.appTintColor, supportsOpacity: false) {
                        Label("App Tint", systemImage: "paintbrush")
                    }
#if targetEnvironment(macCatalyst)
#else
                    Toggle(isOn: $userSettings.hapticFeedback) {
                        Label("Haptic Feedback", systemImage: "waveform.path")
                    }
                    .toggleStyle(SwitchToggleStyle(tint: .accentColor))
#endif
                }
                
                if userService.userData != nil {
                    Section(header: Text("Alert Notifications"),
                            footer: Text("Get instant push notifications for alerts from your Netdata instance. Paste the setup snippet at the end of health_alarm_notify.conf on each Netdata Agent. Tapping an alert opens that server's alarms.")) {
                        Toggle(isOn: $alertNotifications) {
                            Label("Enable alerts", systemImage: "bell")
                        }
                        .toggleStyle(SwitchToggleStyle(tint: .accentColor))
                        .onChange(of: alertNotifications) { _, enabled in
                            Task {
                                do {
                                    if enabled && !hasPushPermission {
                                        let authOptions: UNAuthorizationOptions = [.alert, .badge, .sound]
                                        let result = try await UNUserNotificationCenter.current().requestAuthorization(
                                            options: authOptions
                                        )
                                        
                                        if (!result) {
                                            alertNotifications = false
                                            showPushPermissionAlert = true
                                        }
                                    }
                                    
                                    await userService.toggleAlerts(enabled: enabled)
                                } catch {
                                    print("Failed to fetch push permission", error)
                                }
                            }
                        }
                        .onChange(of: scenePhase) { _, newScenePhase in
                            switch newScenePhase {
                            case .active:
                                print("App is in the foreground")
                                Task {
                                    let settings = await UNUserNotificationCenter.current().notificationSettings()
                                    hasPushPermission = settings.authorizationStatus == .authorized
                                }
                            case .inactive:
                                print("App is inactive")
                            case .background:
                                print("App is in the background")
                            @unknown default:
                                print("Unknown scene phase")
                            }
                        }
                        
                        if let tokens = userService.userData?.device_tokens, alertNotifications {
                            makeRow(image: "macbook.and.ipad", text: "\(tokens.count) devices registered")
                        }
                        
                        if alertNotifications, let apiKey = userService.userData?.api_key {
                            let snippet = UserService.alertSetupSnippet(apiKey: apiKey)
                            
                            Button(action: {
                                Task { await sendTestNotification() }
                            }) {
                                HStack {
                                    Label("Send test notification", systemImage: "paperplane")
                                        .foregroundColor(.accentColor)
                                    Spacer()
                                    if isSendingTestNotification {
                                        ProgressView()
                                    }
                                }
                            }
                            .disabled(isSendingTestNotification)
                            
                            Button(action: {
                                UIPasteboard.general.string = snippet
                                presentToast(title: "Setup snippet copied")
                            }) {
                                Label("Copy setup snippet", systemImage: "doc.on.doc")
                                    .foregroundColor(.accentColor)
                            }
                            
                            ShareLink(item: snippet,
                                      subject: Text("Netdata alert setup"),
                                      preview: SharePreview("Netdata alert setup")) {
                                Label("Share setup snippet", systemImage: "square.and.arrow.up")
                                    .foregroundColor(.accentColor)
                            }
                            
                            Button(action: {
                                showRotateApiKeyAlert = true
                            }) {
                                Label("Rotate API key", systemImage: "exclamationmark.arrow.circlepath")
                                    .foregroundColor(.red)
                            }
                            .alert(isPresented: $showRotateApiKeyAlert) {
                                Alert(title: Text("Confirm API Key Rotation"),
                                      message: Text("Rotating your API key will immediately generate a new key and deactivate the current one. Servers stop sending alerts until you replace the setup snippet on them. Do you want to proceed?"),
                                      primaryButton: .default(Text("Confirm")) {
                                    Task {
                                        await userService.rotateApiKey()
                                    }
                                },
                                      secondaryButton: .cancel())
                            }
                        }
                        
                        makeRow(image: "server.rack", text: "View configuration guide",
                                link: URL(string: "https://github.com/arjunkomath/netdata-ios/blob/main/docs/alert-notifications.md")!)
                    }
                }
                
                if userSettings.bookmarks.count > 0 {
                    Section(header: Text("Pinned charts")) {
                        ForEach(userSettings.bookmarks, id: \.self) { chart in
                            Label(chart, systemImage: "pin")
                        }
                        .onDelete(perform: deleteBookmarks)
                        .onMove { userSettings.bookmarks.move(fromOffsets: $0, toOffset: $1) }
                    }
                }
                
                if userSettings.ignoredAlarms.count > 0 {
                    Section(header: Text("Hidden alarms")) {
                        ForEach(userSettings.ignoredAlarms, id: \.self) { alarm in
                            Label(alarm, systemImage: "alarm")
                        }
                        .onDelete(perform: deleteIgnoredAlarms)
                    }
                }
                
                Section(header: Text("Data")) {
                    makeRow(image: self.serverService.isCloudEnabled ? "icloud.fill" : "icloud.slash",
                            text: "iCloud Sync \(self.serverService.isCloudEnabled ? "Active" : "Failed")",
                            color: self.serverService.isCloudEnabled ? .green : .red)
                    makeRow(image: "server.rack",
                            text: "DB Sync \(Auth.auth().currentUser != nil ? "Active" : "Failed")",
                            color: Auth.auth().currentUser != nil ? .green : .red)
                }
                
                Section(
                    header: Text("About"),
                    footer: Text("Please note that this app is an independent iOS/macOS client and is not officially affiliated with, authorized, maintained, sponsored, or endorsed by Netdata (Netdata Inc) or any of its affiliates or subsidiaries. This application is open-source, and it operates by utilizing the APIs provided by Netdata.")
                ) {
                    makeRow(image: "desktopcomputer", text: "Source code",
                            link: URL(string: "https://github.com/arjunkomath/netdata-ios")!)
                    SupportOptions()
                    
                    Button(action: {
                        requestReview()
                    }) {
                        Label("Write a review", systemImage: "square.and.pencil")
                            .foregroundColor(.accentColor)
                    }
                    
                    makeDetailRow(image: "tag",
                                  text: "App version",
                                  detail: "\(versionNumber) (\(buildNumber))")
                }
            }
            .task {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                hasPushPermission = settings.authorizationStatus == .authorized
                alertNotifications = hasPushPermission && (userService.userData?.enable_alert_notifications ?? false)
            }
            .listStyle(.sidebar)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    dismissButton
                }
            }
            .toast(isPresenting: $showToast) {
                AlertToast(
                    displayMode: .banner(.pop),
                    type: toastIsError ? .error(.red) : .complete(.green),
                    title: toastTitle,
                    subTitle: toastSubtitle
                )
            }
            .alert(isPresented: $showPushPermissionAlert) {
                Alert(title: Text("Enable push notifications"),
                      message: Text("You will receive instant push notifications for alerts from your Netdata instance."),
                      primaryButton: .default(Text("Open Settings")) {
                    Task {
                        await UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    }
                },
                      secondaryButton: .cancel())
            }
        }
    }
    
    private var dismissButton: some View {
        Button(action: {
            dismiss()
        }) {
            Label("Close", systemImage: "xmark")
        }
    }
    
    private func presentToast(title: String, subtitle: String? = nil, isError: Bool = false) {
        toastTitle = title
        toastSubtitle = subtitle
        toastIsError = isError
        showToast = true
    }
    
    private func sendTestNotification() async {
        isSendingTestNotification = true
        defer { isSendingTestNotification = false }
        
        do {
            try await userService.sendTestNotification()
            presentToast(title: "Test notification sent")
        } catch {
            presentToast(title: "Test notification failed", subtitle: error.localizedDescription, isError: true)
        }
    }
    
    private func deleteBookmarks(at offsets: IndexSet) {
        userSettings.bookmarks.remove(atOffsets: offsets)
    }
    
    private func deleteIgnoredAlarms(at offsets: IndexSet) {
        userSettings.ignoredAlarms.remove(atOffsets: offsets)
    }
}

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
    }
}
