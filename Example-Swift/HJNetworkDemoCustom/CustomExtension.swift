//
//  CustomExtension.swift
//  HJNetworkDemoCustom
//
//  An extension of an extension point that the app itself defines (iOS 26): a process that the app starts and calls.
//

import ExtensionFoundation
import Foundation

nonisolated final class Service: NSObject, ExtensionService {
    func run(reply: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            _ = await ExtensionWork.run(as: "自定义扩展", cacheRead: nil)
            reply()
        }
    }
}

@main
struct CustomExtension: AppExtension {
    @AppExtensionPoint.Bind var extensionPoint: AppExtensionPoint {
        AppExtensionPoint.Identifier(host: "navy.HJNetworkDemo", name: "demo")
    }

    var configuration: some AppExtensionConfiguration {
        ConnectionHandler { connection in
            connection.exportedInterface = NSXPCInterface(with: ExtensionService.self)
            connection.exportedObject = Service()
            connection.resume()
            return true
        }
    }
}
