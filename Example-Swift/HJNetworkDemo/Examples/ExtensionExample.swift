//
//  ExtensionExample.swift
//  HJNetworkDemo
//
//  The app and its extensions use one cache at the same time. The extensions also retry a request and upload a file.
//

import SwiftUI

struct ExtensionExample: View {
    @State private var log = ExampleLog()

    var body: some View {
        ExamplePage(
            title: "App 扩展",
            summary: "App 先缓存一个响应，扩展读到它并换成新的，然后重试一个请求、分片上传一个文件，App 再读到扩展更新的缓存。小组件要先放到主屏幕。通知扩展在真机上收到推送才会运行；模拟器不会启动它，由 App 直接运行它的代码。",
            actions: ["自定义扩展", "操作扩展", "小组件", "通知扩展"].map { name in ExampleAction(title: name) { run(name) } },
            log: log
        )
    }

    private func run(_ name: String) {
        Task {
            guard let work = await ExtensionWork.prepare(server: DMDemoServer.baseUrl()) else { return log.add("请求失败，或没有 App Group 的访问权限") }
            let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
            guard let controller = scene?.keyWindow?.rootViewController else { return }
            if let missing = await ExtensionLauncher.start(name, from: controller) { return log.add(missing) }
            log.add("等待\(name)")
            for line in await work.waitForExtension(name, seconds: 30) { log.add(line) }
        }
    }
}
