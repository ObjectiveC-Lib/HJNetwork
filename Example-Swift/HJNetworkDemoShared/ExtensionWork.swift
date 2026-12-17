//
//  ExtensionWork.swift
//  HJNetworkDemo
//
//  What all the extensions of the example do, and how the app finds the results. Both use one cache at the same time.
//  The Objective-C example has the same in DMExtensionWork.
//

import Foundation
import HJNetwork
import HJNetworkRetryRequest
import HJNetworkUpload

@MainActor
struct ExtensionWork {
    private let identifier: String
    private let server: String
    /// The response that the app has cached
    private var uuid: String?

    /// In the shared cache: the address of the server and the id of the last work
    private static let key = "extension work"

    private var uuidRequest: SharedRequest { SharedRequest(server + "uuid") }

    /// Each run has its own, so that the app does not take the result of an earlier one: the system runs a widget when it wants
    private func resultKey(_ name: String) -> String { "extension result \(name) \(identifier)" }

    private static func store(_ object: NSCoding, _ key: String) {
        SharedAgent.cache?.setObject(object, forKey: key, withExtendedData: 1)
        _ = SharedAgent.cache?.totalCost()    // waits until it is written, and the other process can read it
    }

    // MARK: - In the app

    /// Before an extension is started: caches a response, and stores the address of the server for the extension.
    /// nil if the app has no access to the app group, or if the request failed.
    static func prepare(server: String) async -> ExtensionWork? {
        var work = ExtensionWork(identifier: UUID().uuidString, server: server)
        guard SharedAgent.cache != nil, let uuid = await work.uuidRequest.load(useCache: false).uuid else { return nil }
        work.uuid = uuid
        store(["id": work.identifier, "server": server] as NSDictionary, key)
        return work
    }

    /// Waits until the extension has stored its results, for at most `seconds`. `name` is the one that the extension uses.
    func waitForExtension(_ name: String, seconds: Double) async -> [String] {
        let limit = Date.now.addingTimeInterval(seconds)
        while Date.now < limit {
            if let lines = SharedAgent.cache?.object(forKey: resultKey(name)) as? [String] {
                SharedAgent.cache?.removeObject(forKey: resultKey(name))
                // The app has its own response in memory. The extension has replaced it.
                let cached = await uuidRequest.load(useCache: true)
                return lines + ["App 读到\(name)更新的缓存：\(cached.isFromCache && cached.uuid != uuid ? "是" : "否")"]
            }
            try? await Task.sleep(for: .seconds(0.5))
        }
        return ["\(name)没有结果：没有运行，或被系统结束"]
    }

    // MARK: - In an extension

    /// Finds the response that the app has cached and replaces it, then retries a request and uploads a file. The results go to
    /// the shared cache too. `cacheRead` is called before the retry and the upload.
    static func run(as name: String, cacheRead: (() -> Void)?) async -> [String] {
        guard let stored = SharedAgent.cache?.object(forKey: key) as? [String: String], let id = stored["id"], let server = stored["server"] else {
            cacheRead?()
            return ["请先在 App 里运行一次"]
        }
        let work = ExtensionWork(identifier: id, server: server)
        let isFromCache = await work.uuidRequest.load(useCache: true).isFromCache
        // Loads a new response, which replaces that of the app
        _ = await work.uuidRequest.load(useCache: false)
        return await withCheckedContinuation { continuation in
            var lines = ["\(name)读到 App 的缓存：\(isFromCache ? "是" : "否")"]
            let finish: (String) -> Void = { line in
                lines.append(line)
                guard lines.count == 3 else { return }
                // Here, not after the await: the time that the system gives an action ends when the last completion returns
                store(lines as NSArray, work.resultKey(name))
                continuation.resume(returning: lines)
            }
            work.retry(name, completion: finish)
            work.upload(name, completion: finish)
            cacheRead?()
        }
    }

    /// The first 2 answers are 503
    private func retry(_ name: String, completion: @escaping (String) -> Void) {
        let url = "\(server)flaky/2?id=\(UUID().uuidString)"
        let config = HJRetryRequestConfig.default()     // allowBackground is true
        config.retryInterval = 1
        nonisolated(unsafe) var attempts = 0            // one attempt at a time
        HJRetryRequestManager.request(with: config, retryRequest: { @Sendable in
            attempts += 1
            return SharedRequest(url)
        }, requestProgress: nil, requestCompletion: { status, _, _ in
            completion("\(name)重试\(status == .success ? "成功" : "失败")：第 \(attempts) 次")
        })
    }

    private func upload(_ name: String, completion: @escaping (String) -> Void) {
        let url = server + "delay/1"
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try? Data(count: 1 << 20).write(to: file)
        let config = HJUploadConfig()
        config.fragmentEnable = true
        config.fragmentSize = 256 << 10
        config.allowBackground = true
        HJUploadManager.upload(withFilePath: file.path, url: nil, config: config, preprocess: nil, uploadRequest: { @Sendable fragment in
            SharedRequest(url, fragment: fragment)
        }, uploadProgress: nil, uploadCompletion: { status, _, info, _ in
            try? FileManager.default.removeItem(at: file)
            completion("\(name)上传\(status == .success ? "成功" : "失败")：\((info as? NSDictionary)?.count ?? 0) 片")
        })
    }
}
