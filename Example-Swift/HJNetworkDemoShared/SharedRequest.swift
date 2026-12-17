//
//  SharedRequest.swift
//  HJNetworkDemo
//
//  Used by the app and by its extensions.
//

import AFNetworking
import Foundation
import HJNetwork
import HJNetworkUpload

/// The class is part of the key of a cached response, so its name must be the same in all processes. Without @objc(…) a Swift
/// class has the name of the module before its own, and that is another one in each extension.
@objc(SharedAgent)
nonisolated final class SharedAgent: HJNetworkAgent, @unchecked Sendable {
    /// In the app group. nil if the app has no access to it.
    static let cache: HJNetworkCache? = {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.navy.HJNetworkDemo")
        // multiProcess in every process that uses this folder
        return group.flatMap { HJNetworkCache(path: $0.appending(path: "Library/Caches/HJNetworkCache").path, multiProcess: true) }
    }()

    private static let instance: SharedAgent = {
        let config = HJNetworkConfig()
        config.cacheStorage = cache
        return SharedAgent(config: config)
    }()

    override class func shared() -> Self {
        instance as! Self
    }
}

/// Its responses are cached for 60 seconds, in a folder of the app group: the app and its extensions find those of each other.
nonisolated final class SharedRequest: HJBaseRequest, @unchecked Sendable {
    private let url: String
    private let fragment: HJUploadFileFragment?

    init(_ url: String, fragment: HJUploadFileFragment? = nil) {
        self.url = url
        self.fragment = fragment
        super.init()
        guard let fragment else { return }
        constructingBodyBlock = { @Sendable form in
            // Not fetchData: the system frees the data late, and an extension has little memory
            form.appendPart(with: HJUploadInputStream(fragment: fragment), name: "file", fileName: fragment.block?.name ?? "file",
                            length: Int64(fragment.size), mimeType: "application/octet-stream")
        }
    }

    override class func agentClass() -> AnyClass { SharedAgent.self }

    override func requestUrl() -> String { url }
    override func requestMethod() -> HJRequestMethod { fragment == nil ? .GET : .POST }
    override func cacheTimeInSeconds() -> Int { fragment == nil ? 60 : -1 }

    /// The default User-Agent has the name of the app or the extension. With it, neither would find the responses of the other.
    override func cacheFileNameFilter(forRequestHeaders headers: [String: String]) -> [String: String] {
        super.cacheFileNameFilter(forRequestHeaders: headers).filter { $0.key != "user-agent" }
    }

    /// The uuid that the server sent; nil after a failure.
    @MainActor
    func load(useCache: Bool) async -> (uuid: String?, isFromCache: Bool) {
        await withCheckedContinuation { continuation in
            let finish: (HJCoreRequest) -> Void = { _ in
                let json = self.responseJSONObject as? [String: String]
                continuation.resume(returning: (json?["uuid"], self.isDataFromCache()))
            }
            setCompletionBlockWithSuccess(finish, failure: finish)
            if useCache { start() } else { startWithoutCache() }
        }
    }
}
