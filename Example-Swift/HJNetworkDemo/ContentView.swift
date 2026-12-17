//
//  ContentView.swift
//  HJNetworkDemo
//

import SwiftUI

/// Examples of HJNetwork, one page per feature. The requests go to DMDemoServer, inside this app.
struct ContentView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("HJNetwork") {
                    NavigationLink("基本请求：HJBaseRequest") { BasicExample() }
                    NavigationLink("缓存：cacheTimeInSeconds") { CacheExample() }
                    NavigationLink("批量请求：HJBatchRequest") { BatchExample() }
                    NavigationLink("链式请求：HJChainRequest") { ChainExample() }
                    NavigationLink("断点下载：resumableDownloadPath") { ResumableDownloadExample() }
                }
                Section("HJNetworkRetryRequest") {
                    NavigationLink("失败重试：HJRetryRequestManager") { RetryExample() }
                }
                Section("HJNetworkUpload") {
                    NavigationLink("分片上传：HJUploadManager") { UploadExample() }
                }
                Section("HJNetworkDownload") {
                    NavigationLink("断点下载：HJDownloadSessionManager") { DownloadManagerExample() }
                }
                Section("HJNetworkDNS") {
                    NavigationLink("域名映射：HJDNSResolveManager") { DNSExample() }
                }
                Section("App 扩展") {
                    NavigationLink("自定义扩展、操作扩展、小组件、通知扩展") { ExtensionExample() }
                }
            }
            .navigationTitle("HJNetwork 示例")
        }
    }
}

#Preview {
    ContentView()
}
