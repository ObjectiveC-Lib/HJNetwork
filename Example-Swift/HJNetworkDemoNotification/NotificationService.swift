//
//  NotificationService.swift
//  HJNetworkDemoNotification
//
//  Runs for a push with "mutable-content": 1, before it is shown. The system gives it about 30 seconds.
//

import UserNotifications

@objc(NotificationService)
final class NotificationService: UNNotificationServiceExtension {
    /// Used on the main thread. nil after the notification was delivered, which is allowed only once.
    nonisolated(unsafe) private var deliver: ((UNNotificationContent) -> Void)?
    nonisolated(unsafe) private var content = UNMutableNotificationContent()

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        nonisolated(unsafe) let contentHandler = contentHandler
        Task { @MainActor in
            deliver = contentHandler
            content = request.content.mutableCopy() as! UNMutableNotificationContent
            content.body = await ExtensionWork.run(as: "通知扩展", cacheRead: nil).joined(separator: "\n")
            finish()
        }
    }

    /// The time is used up. Without this the system shows what was sent.
    override func serviceExtensionTimeWillExpire() {
        Task { @MainActor in finish() }
    }

    @MainActor
    private func finish() {
        deliver?(content)
        deliver = nil
    }
}
