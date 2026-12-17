//
//  ModuleExamples.swift
//  HJNetworkDemo
//
//  The optional products: HJNetworkRetryRequest, HJNetworkUpload, HJNetworkDownload, HJNetworkDNS.
//

import SwiftUI
import AFNetworking
import HJNetwork
import HJNetworkRetryRequest
import HJNetworkUpload
import HJNetworkDownload
import HJNetworkDNS

// MARK: - Retry

/// Counts the attempts; the retryRequest block runs on a background queue.
nonisolated final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

struct RetryExample: View {
    @State private var log = ExampleLog()

    var body: some View {
        ExamplePage(
            title: "失败重试",
            summary: "HJRetryRequestManager 在请求失败后按 HJRetryRequestConfig 的次数和间隔重试。只重试连接错误和 408、425、429、5xx，可用 shouldRetryBlock 修改。每次尝试都会调用 retryRequest 取一个新的请求；成功或次数用完后回调一次 completion。",
            actions: [
                ExampleAction(title: "前 2 次返回 503，第 3 次成功") { start(failures: 2) },
                ExampleAction(title: "一直返回 503") { start(failures: .max) },
            ],
            log: log
        )
    }

    private func start(failures: Int) {
        let config = HJRetryRequestConfig.default()
        config.retryCount = 3
        config.retryInterval = 1
        let counter = AttemptCounter()
        HJRetryRequestManager.request(with: config, retryRequest: { @Sendable [log] in
            let attempt = counter.next()
            log.post("第 \(attempt) 次尝试")
            return DemoRequest(attempt <= failures ? "status/503" : "get")
        }, requestProgress: { @Sendable _ in
        }, requestCompletion: { status, _, error in
            switch status {
            case .success: log.add("成功")
            case .cancel: log.add("已取消")
            default: log.add("失败：\(error?.localizedDescription ?? "")")
            }
        })
    }
}

// MARK: - Upload

/// Uploads one fragment of the file as multipart/form-data.
nonisolated final class FragmentRequest: DemoRequest, @unchecked Sendable {
    init(fragment: HJUploadFileFragment) {
        super.init("delay/1", method: .POST) // answers after 1 second, so that there is time to cancel
        let data = fragment.fetchData() ?? Data()
        let name = fragment.block?.name ?? "file"
        constructingBodyBlock = { @Sendable form in
            form.appendPart(withFileData: data, name: "file", fileName: name, mimeType: "application/octet-stream")
        }
    }

    override func requestSerializerType() -> HJRequestSerializerType { .HTTP }
    override func requestTimeoutInterval() -> TimeInterval { 60 }
}

struct UploadExample: View {
    @State private var log = ExampleLog()
    @State private var key: String?

    var body: some View {
        ExamplePage(
            title: "分片上传",
            summary: "HJUploadManager 按 fragmentSize 把文件分片，每个分片调用一次 uploadRequest 取上传请求，并汇总进度。这里上传一个 1 MB 的临时文件，每片 256 KB；cancelUpload 用返回的 key 取消。",
            actions: [
                ExampleAction(title: "上传 1 MB 文件") { start() },
                ExampleAction(title: "cancelUpload") {
                    guard let key else { return log.add("没有进行中的上传") }
                    HJUploadManager.cancelUpload(key)
                },
            ],
            log: log
        )
    }

    private func start() {
        guard key == nil else { return log.add("正在上传") }
        let file = URL.temporaryDirectory.appending(path: "upload.bin")
        do {
            try Data(count: 1024 * 1024).write(to: file)
        } catch {
            return log.add("创建文件失败：\(error.localizedDescription)")
        }

        let config = HJUploadConfig()
        config.fragmentEnable = true
        config.fragmentSize = 256 * 1024

        log.progress = 0
        log.add("开始")
        key = HJUploadManager.upload(withFilePath: file.path, url: nil, config: config, preprocess: { @Sendable [log] block in
            // Runs on a background queue before the upload; setting block.error here stops it.
            log.post("共 \(block?.fragments.count ?? 0) 片")
            return nil
        }, uploadRequest: { @Sendable [log] fragment in
            guard let fragment else { return nil }
            log.post("上传第 \(fragment.index) 片，\(fragment.size) 字节")
            return FragmentRequest(fragment: fragment)
        }, uploadProgress: { @Sendable [log] progress in
            log.postProgress(progress?.fractionCompleted ?? 0)
        }, uploadCompletion: { status, _, _, error in
            switch status {
            case .success: log.add("上传成功")
            case .cancel: log.add("已取消")
            default: log.add("上传失败：\(error?.localizedDescription ?? "")")
            }
            key = nil
        })
    }
}

// MARK: - Download

struct DownloadManagerExample: View {
    @State private var log = ExampleLog()
    @State private var manager: HJDownloadSessionManager = HJDownloadSessionManager(HJNetworkConfig())
    @State private var task: HJDownloadSessionTask?

    private let target = URL.cachesDirectory.appending(path: "session-manager.bin")
    private let partial = URL.cachesDirectory.appending(path: "session-manager.part")

    var body: some View {
        ExamplePage(
            title: "HJDownloadSessionManager",
            summary: "不依赖 HJBaseRequest 的断点下载：数据边收边写入 cachePath，完成后移到 targetPath。取消后保留已下载的部分，再次下载时用 Range 从文件末尾继续。文件 100 KB，服务器在约 8 秒内发完。",
            actions: [
                ExampleAction(title: "开始 / 继续下载") { start() },
                ExampleAction(title: "暂停：cancel") {
                    guard let task else { return log.add("没有进行中的下载") }
                    task.task.cancel()
                },
            ],
            log: log
        )
        .onDisappear { task?.task.cancel() }
    }

    private func start() {
        guard task == nil else { return log.add("正在下载") }
        let url = URL(string: DMDemoServer.url(withPath: "file/102400?seconds=8"))!
        let download = manager.downloadTaskBreakPoints(
            with: URLRequest(url: url),
            targetPath: target.path,
            cachePath: partial.path,
            shouldResume: true,
            completionHandler: { _, _, error in
                if let error {
                    log.add("停止：\(error.localizedDescription)")
                } else {
                    let size = (try? Data(contentsOf: target).count) ?? 0
                    log.add("完成，文件 \(size) 字节")
                }
                task = nil
            }
        )
        download.shouldOverwrite = true
        // Called on the main queue unless progressiveDownloadCallbackQueue is set.
        let first = FirstProgress()
        download.setProgressiveDownloadProgressBlock { task, _, _, _, read, expected in
            if first.take() { log.add("从 \(task.offsetContentLength) / \(expected) 字节开始") }
            if expected > 0 { log.progress = min(Double(read) / Double(expected), 1) }
        }
        log.add("开始")
        task = download
        download.resume()
    }
}

// MARK: - DNS

struct DNSExample: View {
    @State private var log = ExampleLog()
    @State private var resolver: HJDNSResolveManager = {
        let resolver = HJDNSResolveManager()
        resolver.setDefaultDNS([
            "https://api.example.com": ["https://203.0.113.1", "https://203.0.113.2", "https://backup.example.com"],
        ])
        return resolver
    }()
    @State private var node: HJDNSNode?

    private let url = URL(string: "https://api.example.com/v1/user")!

    var body: some View {
        ExamplePage(
            title: "域名映射",
            summary: "HJDNSResolveManager 把域名换成配置好的 IP 或备用域名，resolveURL 返回新地址和请求要带的 Host。某个地址不可用时用 setNegativeUrl 标记，下次换用其他地址。接入请求：在 HJNetworkConfig.dnsNodeBlock 里返回这个结果，并让请求的 useDNS 返回 true。本页只做映射，不发请求。",
            actions: [
                ExampleAction(title: "解析 \(url.absoluteString)") {
                    node = resolver.resolve(url)
                    log.add("url = \(node?.url ?? "无")，host = \(node?.host ?? "无")")
                },
                ExampleAction(title: "把上次的结果标记为不可用") {
                    guard let address = node?.url else { return log.add("请先解析") }
                    resolver.setNegativeUrl(address, host: url.host())
                    log.add("已标记 \(address)")
                },
            ],
            log: log
        )
    }
}
