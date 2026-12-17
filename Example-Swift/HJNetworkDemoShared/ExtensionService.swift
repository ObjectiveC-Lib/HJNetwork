//
//  ExtensionService.swift
//  HJNetworkDemo
//

import Foundation

/// What the app calls in the custom extension
@objc nonisolated protocol ExtensionService {
    /// See ExtensionWork. `reply` is called when the results are in the shared cache.
    func run(reply: @escaping @Sendable () -> Void)
}
