//
//  ActionRequestHandler.swift
//  HJNetworkDemoAction
//
//  An action in the share sheet, without a user interface.
//

import Foundation

@objc(ActionRequestHandler)
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        nonisolated(unsafe) let context = context
        Task { @MainActor in
            _ = await ExtensionWork.run(as: "操作扩展", cacheRead: {
                // The retry and the upload go on after this: with `allowBackground` HJTask asks the system for the time, which
                // decides how much it gives. For a long upload or download use a background URLSession.
                context.completeRequest(returningItems: nil)
            })
        }
    }
}
