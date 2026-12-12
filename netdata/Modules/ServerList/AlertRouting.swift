//
//  AlertRouting.swift
//  netdata
//

import Foundation

/// Identifies which server an alert notification is about, from the fields `custom_sender` sends.
struct AlertRoute: Equatable {
    /// Machine GUID of the Agent that sent the alert. For a Child's alert, this is the Parent.
    let agentGuid: String?
    /// Machine GUID of the host that raised the alert. Older Agents don't send it.
    let hostGuid: String?

    init?(userInfo: [AnyHashable: Any]) {
        guard userInfo["type"] as? String == "alert" else { return nil }

        agentGuid = Self.guid(userInfo["agent_guid"])
        hostGuid = Self.guid(userInfo["host_guid"])

        if agentGuid == nil && hostGuid == nil {
            return nil
        }
    }

    private static func guid(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Holds a tapped alert until the server list can open it: on a cold launch the tap arrives before
/// servers have loaded from CloudKit.
@MainActor final class NotificationRouter: ObservableObject {
    static let shared = NotificationRouter()

    @Published var pendingAlert: AlertRoute?
}

struct AlertServerMatch {
    let server: NDServer
    /// The Child to select in the node picker, or nil to view the Agent itself.
    let nodeGuid: String?
}

enum AlertServerResolver {
    /// Matches on the GUIDs saved when each server was added. `servers` should be in preference order,
    /// since the same Agent can be saved more than once (e.g. under a LAN and a public URL).
    static func match(_ route: AlertRoute, in servers: [NDServer]) -> AlertServerMatch? {
        match(route, in: servers.map { ($0, $0.serverInfo?.uid) })
    }

    /// For when the saved GUIDs are stale, e.g. after Netdata was reinstalled. Asks every server for its
    /// current GUID, so it's only worth doing after a tap that matched nothing.
    static func matchLive(_ route: AlertRoute, in servers: [NDServer]) async -> (match: AlertServerMatch, info: ServerInfo)? {
        let infos = await withTaskGroup(of: (Int, ServerInfo?).self) { group in
            for (index, server) in servers.enumerated() {
                group.addTask {
                    (index, try? await NetdataClient.shared.getInfo(baseUrl: server.url,
                                                                    basicAuthBase64: server.basicAuthBase64))
                }
            }

            var infos = [ServerInfo?](repeating: nil, count: servers.count)
            for await (index, info) in group {
                infos[index] = info
            }
            return infos
        }

        let candidates = zip(servers, infos).map { ($0, $1?.uid) }
        guard let match = match(route, in: candidates),
              let index = servers.firstIndex(where: { $0.id == match.server.id }),
              let info = infos[index] else {
            return nil
        }
        return (match, info)
    }

    private static func match(_ route: AlertRoute, in candidates: [(NDServer, String?)]) -> AlertServerMatch? {
        func server(withGuid guid: String) -> NDServer? {
            candidates.first { $0.1?.lowercased() == guid }?.0
        }

        // The alerting host itself may be saved, even when it streams to a Parent that sent the alert.
        if let hostGuid = route.hostGuid, let server = server(withGuid: hostGuid) {
            return AlertServerMatch(server: server, nodeGuid: nil)
        }

        if let agentGuid = route.agentGuid, let server = server(withGuid: agentGuid) {
            let nodeGuid = route.hostGuid == agentGuid ? nil : route.hostGuid
            return AlertServerMatch(server: server, nodeGuid: nodeGuid)
        }

        return nil
    }
}
