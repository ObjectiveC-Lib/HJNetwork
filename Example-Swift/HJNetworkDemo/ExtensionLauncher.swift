//
//  ExtensionLauncher.swift
//  HJNetworkDemo
//
//  Starts the extensions. Both examples use this file: the custom extension and the widget have only a Swift API.
//

import ExtensionFoundation
import UIKit
import UserNotifications
import WidgetKit

@available(iOS 26, *)
extension AppExtensionPoint {
    @Definition static var demo: AppExtensionPoint {
        Name("demo")
        UserInterface(false)
        Scope(restriction: .application)
    }
}

/// Public: Objective-C finds it in HJNetworkDemo-Swift.h.
@MainActor @objc(DMExtensionLauncher)
public final class ExtensionLauncher: NSObject {
    /// Starts it, or asks the system or the user to. Returns what is missing for that, or nil.
    @objc public static func start(_ name: String, from controller: UIViewController) async -> String? {
        switch name {
        case "自定义扩展":
            guard #available(iOS 26, *) else { return "自定义扩展需要 iOS 26" }
            do {
                try await runCustomExtension()
                return nil
            } catch {
                return "自定义扩展启动失败：\(error.localizedDescription)"
            }
        case "操作扩展":
            return await share(from: controller) ? nil : "没有选择扩展"
        case "小组件":
            let isInstalled = await withCheckedContinuation { continuation in
                WidgetCenter.shared.getCurrentConfigurations { continuation.resume(returning: (try? $0.get())?.isEmpty == false) }
            }
            guard isInstalled else { return "请先把小组件放到主屏幕" }
            WidgetCenter.shared.reloadAllTimelines()
            return nil
        case "通知扩展":
            // The system does not run the extension if it may not show the notification
            let center = UNUserNotificationCenter.current()
            center.delegate = presenter
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return "没有通知权限" }
            #if targetEnvironment(simulator)
            runNotificationService()
            #endif
            return nil
        default:
            return "没有这个扩展：\(name)"
        }
    }

    /// Returns when it has finished.
    @available(iOS 26, *)
    private static func runCustomExtension() async throws {
        let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .demo)
        for _ in 0..<50 where monitor.identities.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        guard let identity = monitor.identities.first else { throw CocoaError(.featureUnsupported) }
        let process = try await AppExtensionProcess(configuration: .init(appExtensionIdentity: identity))
        defer { process.invalidate() }
        let connection = try process.makeXPCConnection()
        connection.remoteObjectInterface = NSXPCInterface(with: ExtensionService.self)
        connection.resume()
        defer { connection.invalidate() }
        // One of the two is called, once
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let service = connection.remoteObjectProxyWithErrorHandler { continuation.resume(throwing: $0) } as! ExtensionService
            service.run { continuation.resume() }
        }
    }

    /// Returns whether an action was chosen.
    private static func share(from controller: UIViewController) async -> Bool {
        await withCheckedContinuation { continuation in
            let sheet = UIActivityViewController(activityItems: ["HJNetwork"], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = controller.view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 0, height: 0)
            sheet.completionWithItemsHandler = { _, completed, _, _ in continuation.resume(returning: completed) }
            controller.present(sheet, animated: true)
        }
    }

    #if targetEnvironment(simulator)
    /// `simctl push` shows a notification without the extension. So its code runs here, in the process of the app: this
    /// shows what it does, but not that the system starts it.
    private static func runNotificationService() {
        let content = UNMutableNotificationContent()
        content.title = "HJNetwork"
        let service = (NSClassFromString("NotificationService") as! UNNotificationServiceExtension.Type).init()
        service.didReceive(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { content in
            _ = service     // until here, like the system does
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
    #endif

    private static let presenter = NotificationPresenter()
}

/// Shows notifications while the app is open too. The center keeps its delegate weakly.
private nonisolated final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
