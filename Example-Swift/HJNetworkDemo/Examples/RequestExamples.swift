//
//  RequestExamples.swift
//  HJNetworkDemo
//
//  The HJNetwork product: single, cached, batch and chain requests, and a resumable download.
//

import SwiftUI
import HJNetwork

// MARK: - Basic

struct BasicExample: View {
    @State private var log = ExampleLog()

    var body: some View {
        ExamplePage(
            title: "基本请求",
            summary: "继承 HJBaseRequest，重写 requestUrl、requestMethod、requestArgument 等方法描述一个接口（见 DemoRequest），再调用 start。回调在主线程。状态码不是 2xx 时走 failure；stop 取消请求，failure 收到 cancelled。",
            actions: [
                ExampleAction(title: "GET") {
                    send(DemoRequest("get", arguments: ["name": "HJNetwork"])) { "args = \($0.echo("args"))" }
                },
                ExampleAction(title: "POST JSON") {
                    send(DemoRequest("post", method: .POST, arguments: ["name": "HJNetwork"])) { "json = \($0.echo("json"))" }
                },
                ExampleAction(title: "返回 404") {
                    send(DemoRequest("status/404")) { _ in "" }
                },
                ExampleAction(title: "发起后取消") {
                    let request = DemoRequest("delay/5")
                    send(request) { _ in "" }
                    request.stop()
                },
            ],
            log: log
        )
    }

    private func send(_ request: DemoRequest, describe: @escaping (DemoRequest) -> String) {
        log.add("开始 \(request.path)")
        request.startWithCompletionBlock(success: { _ in
            log.add("成功 \(request.responseStatusCode)：\(describe(request))")
        }, failure: { _ in
            log.add("失败 \(request.responseStatusCode)：\(request.error?.localizedDescription ?? "")")
        })
    }
}

// MARK: - Cache

struct CacheExample: View {
    @State private var log = ExampleLog()

    var body: some View {
        ExamplePage(
            title: "缓存",
            summary: "重写 cacheTimeInSeconds 返回缓存有效期（这里 30 秒）。有效期内 start 直接返回缓存，isDataFromCache 为 true；startWithoutCache 忽略缓存并更新它。接口每次返回新的 uuid，uuid 不变说明结果来自缓存。",
            actions: [
                ExampleAction(title: "start：优先用缓存") {
                    let request = makeRequest()
                    request.start()
                },
                ExampleAction(title: "startWithoutCache：重新请求") {
                    let request = makeRequest()
                    request.startWithoutCache()
                },
            ],
            log: log
        )
    }

    private func makeRequest() -> DemoRequest {
        let request = DemoRequest("uuid", cacheSeconds: 30)
        request.setCompletionBlockWithSuccess({ _ in
            let source = request.isDataFromCache() ? "缓存" : "网络"
            log.add("来自\(source)：\(request.json["uuid"] ?? "")")
        }, failure: { _ in
            log.add("失败：\(request.error?.localizedDescription ?? "")")
        })
        return request
    }
}

// MARK: - Batch

struct BatchExample: View {
    @State private var log = ExampleLog()

    var body: some View {
        ExamplePage(
            title: "批量请求",
            summary: "HJBatchRequest 同时发出一组请求，全部成功才回调 success；有请求失败则回调 failure，failedRequest 是第一个失败的请求。",
            actions: [
                ExampleAction(title: "3 个请求，全部成功") {
                    send(["get", "uuid", "headers"])
                },
                ExampleAction(title: "3 个请求，其中一个返回 500") {
                    send(["get", "status/500", "uuid"])
                },
            ],
            log: log
        )
    }

    private func send(_ paths: [String]) {
        log.add("开始 \(paths.joined(separator: "、"))")
        guard let batch = HJBatchRequest(request: paths.map { DemoRequest($0) }) else {
            log.add("创建批量请求失败")
            return
        }
        batch.startWithCompletionBlock(success: { batch in
            let codes = batch.requestArray.map { "\($0.responseStatusCode)" }
            log.add("全部成功：\(codes.joined(separator: "、"))")
        }, failure: { batch in
            let failed = batch.failedRequest as? DemoRequest
            log.add("失败：\(failed?.path ?? "")，\(failed?.error?.localizedDescription ?? "")")
        })
    }
}

// MARK: - Chain

/// HJChainRequest keeps its delegate weakly, so the page owns this object.
final class ChainObserver: NSObject, HJChainRequestDelegate {
    var log: ExampleLog?

    func chainRequestFinished(_ chainRequest: HJChainRequest) {
        log?.add("链式请求全部完成")
    }

    func chainRequestFailed(_ chainRequest: HJChainRequest, failedCoreRequest request: HJCoreRequest) {
        log?.add("链式请求中断：\(request.error?.localizedDescription ?? "")")
    }
}

struct ChainExample: View {
    @State private var log = ExampleLog()
    @State private var observer = ChainObserver()

    var body: some View {
        ExamplePage(
            title: "链式请求",
            summary: "HJChainRequest 依次执行请求：前一个成功后才开始下一个，并且可以在回调里用前一个的结果添加新的请求。任何一个失败，后面的就不再执行。",
            actions: [
                ExampleAction(title: "先取 uuid，再用它发 POST") { start(firstPath: "uuid") },
                ExampleAction(title: "第一个请求就失败") { start(firstPath: "status/500") },
            ],
            log: log
        )
    }

    private func start(firstPath: String) {
        observer.log = log
        let chain = HJChainRequest()
        chain.delegate = observer
        chain.add(DemoRequest(firstPath)) { chain, request in
            let uuid = (request as? DemoRequest)?.json["uuid"] as? String ?? ""
            log.add("第 1 步：uuid = \(uuid)")
            chain.add(DemoRequest("post", method: .POST, arguments: ["uuid": uuid])) { _, request in
                log.add("第 2 步：服务器收到 \((request as? DemoRequest)?.echo("json") ?? "")")
            }
        }
        log.add("开始 \(firstPath)")
        chain.start()
    }
}

// MARK: - Resumable download

struct ResumableDownloadExample: View {
    @State private var log = ExampleLog()
    @State private var request: DemoRequest?

    private let target = URL.cachesDirectory.appending(path: "resumable.bin")

    var body: some View {
        ExamplePage(
            title: "断点下载",
            summary: "设置 resumableDownloadPath 后，GET 请求改为下载到该路径。stop 时保存断点数据，再次对同一路径发起请求会从断点继续（服务器要支持 Range 和 ETag / Last-Modified）。文件 100 KB，服务器在约 8 秒内发完。",
            actions: [
                ExampleAction(title: "开始 / 继续下载") { start() },
                ExampleAction(title: "暂停：stop") {
                    guard let request else { return log.add("没有进行中的下载") }
                    request.stop()
                },
            ],
            log: log
        )
        .onDisappear { request?.stop() }
    }

    private func start() {
        guard request == nil else { return log.add("正在下载") }
        let download = DemoRequest("file/102400?seconds=8")
        download.resumableDownloadPath = target.path
        // Runs on a background queue.
        let first = FirstProgress()
        download.resumableDownloadProgressBlock = { @Sendable [log] progress in
            if first.take() { log.post("从 \(progress.completedUnitCount) / \(progress.totalUnitCount) 字节开始") }
            log.postProgress(progress.fractionCompleted)
        }
        log.add("开始")
        request = download
        download.startWithCompletionBlock(success: { _ in
            let size = (try? Data(contentsOf: target).count) ?? 0
            log.add("完成，文件 \(size) 字节")
            request = nil
        }, failure: { _ in
            log.add("停止：\(download.error?.localizedDescription ?? "")")
            request = nil
        })
    }
}

/// True only for the first call.
nonisolated final class FirstProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.withLock {
            defer { taken = true }
            return !taken
        }
    }
}
