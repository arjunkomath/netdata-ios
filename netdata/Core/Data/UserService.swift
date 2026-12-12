//
//  AuthService.swift
//  netdata
//
//  Created by Arjun on 23/12/2023.
//

import Foundation
import CloudKit
import FirebaseAuth
import FirebaseFirestore
import FirebaseMessaging

@MainActor
class UserService: ObservableObject, PublicCloudService {
    public static let shared = UserService()
    
    let db = Firestore.firestore()
    var listener: ListenerRegistration? = nil
    
    @Published var userData: UserData?
    
    init() {
        Auth.auth().addStateDidChangeListener { (_, user) in
            if let user = user {
                print("AuthService: User found, fetching data")
                
                self.listener?.remove()
                self.listener = self.db
                    .collection("users")
                    .document(user.uid)
                    .addSnapshotListener { documentSnapshot, error in
                        guard let document = documentSnapshot else {
                            print("Error fetching user data: \(error!)")
                            return
                        }
                        guard let _ = document.data() else {
                            print("User data is missing, creating...")
                            Task {
                                try await self.db
                                    .collection("users")
                                    .document(user.uid)
                                    .setData([
                                        "api_key": UUID().uuidString.lowercased(),
                                        "enable_alert_notifications": false,
                                        "device_tokens": []
                                    ])
                            }
                            return
                        }
                        guard let data = try? document.data(as: UserData.self) else {
                            print("Failed to parse user data")
                            return
                        }
                        print("Got user data!")
                        Task {
                            self.userData = data
                        }
                    }
            } else {
                Task {
                    await self.signInUser()
                }
            }
        }
    }
    
    private func signInUser() async {
        do {
            let recordID = try await container.userRecordID()
            print("CloudKit Record ID: \(recordID.recordName)")
            let result = try await AuthAPI.createToken(uid: recordID.recordName)
            try await Auth.auth().signIn(withCustomToken: result.token)
            
            let token = try await Messaging.messaging().token()
            print("UserService: FCM registration token: \(token)")
            await self.updateDeviceToken(token: token)
            
            print("User signed in :)")
        } catch {
            print("Sign in failed: \(error)")
        }
    }
    
    func toggleAlerts(enabled: Bool) async {
        do {
            if let userId = Auth.auth().currentUser?.uid {
                try await self.db
                    .collection("users")
                    .document(userId)
                    .updateData([
                        "enable_alert_notifications": enabled
                    ])
                
                let token = try await Messaging.messaging().token()
                await self.updateDeviceToken(token: token)
            }
        } catch {
            print("Toggle alert failed: \(error)")
        }
    }
    
    func updateDeviceToken(token: String) async {
        do {
            if let userId = Auth.auth().currentUser?.uid,
               let tokens = self.userData?.device_tokens {
                print("Updating device tokens")
                try await self.db
                    .collection("users")
                    .document(userId)
                    .updateData([
                        "device_tokens": Array(Set(tokens + [token]))
                    ])
            }
        } catch {
            print("Toggle alert failed: \(error)")
        }
    }
    
    func rotateApiKey() async {
        do {
            if let userId = Auth.auth().currentUser?.uid {
                try await self.db
                    .collection("users")
                    .document(userId)
                    .updateData([
                        "api_key": UUID().uuidString.lowercased(),
                    ])
            }
        } catch {
            print("Rotate API key failed: \(error)")
        }
    }
    
    static let alertWebhookURL = "https://netdata.techulus.com/webhook/custom-alert-notification"
    
    /// Pasted at the end of the Agent's health_alarm_notify.conf, so it overrides the stock values above it.
    /// Keep in step with docs/alert-notifications.md.
    static func alertSetupSnippet(apiKey: String) -> String {
        #"""
        SEND_CUSTOM="YES"
        DEFAULT_RECIPIENT_CUSTOM="mobile"
        
        custom_sender() {
            info "Start sending custom notification"
        
            curl --silent --show-error --request POST \
              --url '\#(alertWebhookURL)?apiKey=\#(apiKey)' \
              --data-urlencode "title=Alarm raised for ${host}" \
              --data-urlencode "body=${status_message}: ${alarm} ${raised_for}" \
              --data-urlencode "host=${host}" \
              --data-urlencode "agent_guid=${NETDATA_REGISTRY_UNIQUE_ID}" \
              --data-urlencode "host_guid=${child_machine_guid}"
        
            info "Sent custom notification"
        }
        """#
    }
    
    /// Sends a push through the same webhook the Agent uses, which checks the API key, the alerts toggle
    /// and this device's token without involving a server.
    func sendTestNotification() async throws {
        guard let apiKey = userData?.api_key,
              var components = URLComponents(string: Self.alertWebhookURL) else {
            throw TestNotificationError(message: "Your account isn't ready yet. Try again in a moment.")
        }
        components.queryItems = [URLQueryItem(name: "apiKey", value: apiKey)]
        guard let url = components.url else {
            throw TestNotificationError(message: "Invalid webhook URL")
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            "title": "Test notification",
            "body": "Alert notifications are working on this device.",
            "type": "test",
        ])
        
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            // The webhook explains its 4xx responses in plain text, e.g. "No device tokens found".
            if let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty, message.count < 200 {
                throw TestNotificationError(message: message)
            }
            throw TestNotificationError(message: "Request failed (\(statusCode))")
        }
    }
}

struct TestNotificationError: LocalizedError {
    let message: String
    
    var errorDescription: String? { message }
}
