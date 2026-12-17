//
//  DemoRequest.swift
//  HJNetworkDemo
//
//  How an app sets HJNetwork up: an agent with its own configuration, and a request class using it.
//
//  HJNetwork calls the overridden methods on background queues too, so these classes are not
//  main-actor isolated. delegate / success / failure callbacks always arrive on the main queue.
//

import Foundation
import HJNetwork

/// Sends the requests. The configuration (base URL, URL filters, security policy…) belongs to the agent.
nonisolated final class DemoAgent: HJNetworkAgent, @unchecked Sendable {
    private static let instance: DemoAgent = {
        let config = HJNetworkConfig()
        config.baseUrl = DMDemoServer.baseUrl()
        return DemoAgent(config: config)
    }()

    override class func shared() -> Self {
        instance as! Self
    }
}

/// A JSON request. An app usually writes one subclass per API; here the path and arguments are parameters.
nonisolated class DemoRequest: HJBaseRequest, @unchecked Sendable {
    let path: String
    private let method: HJRequestMethod
    private let arguments: [String: String]?
    private let cacheSeconds: Int

    /// - Parameter cacheSeconds: how long a response stays valid in the cache; -1 does not cache.
    init(_ path: String, method: HJRequestMethod = .GET, arguments: [String: String]? = nil, cacheSeconds: Int = -1) {
        self.path = path
        self.method = method
        self.arguments = arguments
        self.cacheSeconds = cacheSeconds
        super.init()
    }

    override class func agentClass() -> AnyClass { DemoAgent.self }

    override func requestUrl() -> String { path }
    override func requestMethod() -> HJRequestMethod { method }
    override func requestArgument() -> Any? { arguments }
    override func requestSerializerType() -> HJRequestSerializerType { method == .GET ? .HTTP : .JSON }
    override func responseSerializerType() -> HJResponseSerializerType { .JSON }
    override func requestTimeoutInterval() -> TimeInterval { 20 }
    override func cacheTimeInSeconds() -> Int { cacheSeconds }

    /// The response JSON as a dictionary.
    var json: [String: Any] { responseJSONObject as? [String: Any] ?? [:] }

    /// The string dictionary the server sends back under `key`, on one line.
    func echo(_ key: String) -> String {
        "\(json[key] as? [String: String] ?? [:])"
    }
}
