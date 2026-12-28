// swift-tools-version:5.9
//
//  Package.swift
//  HJNetwork
//
//  One product per subspec of HJNetwork.podspec, named HJNetwork<Subspec>. The HJNetwork product is
//  the umbrella header plus Request and Cache, the same as the default `pod 'HJNetwork'`.
//
//  Sources are shared with CocoaPods. HJNetwork/include/<Subspec>/HJNetwork holds symlinks to the
//  headers of that subspec, so `#import <HJNetwork/XXX.h>` works with SPM and CocoaPods alike.
//  Resources has the privacy manifests. It is not in the folders of the sources: SPM would find a manifest there twice.
//  Headers that are not public (for example HJNetworkPrivate.h, Common/Internal) have none. When a header is added, moved or removed, update its symlink too.
//
import PackageDescription

/// A target for the subspec `name`; `uses` lists every subspec it uses, indirect ones included.
func subspec(
    _ name: String,
    uses: [String] = [],
    dependencies: [Target.Dependency] = [],
    frameworks: [String] = [],
    privateHeaders: [String] = [],
    privacyManifest: Bool = false   // for the APIs that Apple wants a reason for
) -> Target {
    .target(
        name: "HJNetwork\(name)",
        dependencies: uses.map { .target(name: "HJNetwork\($0)") } + dependencies,
        path: "HJNetwork",
        sources: [name],
        resources: privacyManifest ? [.copy("Resources/\(name)/PrivacyInfo.xcprivacy")] : nil,
        publicHeadersPath: "include/\(name)",
        // the sources import headers by file name
        cSettings: ([name] + uses).map { .headerSearchPath("include/\($0)/HJNetwork") } + privateHeaders.map { .headerSearchPath($0) },
        linkerSettings: frameworks.map { .linkedFramework($0) }
    )
}

let afNetworking: Target.Dependency = .product(name: "AFNetworking", package: "AFNetworking")
let hjCache: Target.Dependency = .product(name: "HJCache", package: "HJCache")
let hjTask: Target.Dependency = .product(name: "HJTask", package: "HJTask")

let package = Package(
    name: "HJNetwork",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(name: "HJNetwork", targets: ["HJNetwork"]),
        .library(name: "HJNetworkCommon", targets: ["HJNetworkCommon"]),
        .library(name: "HJNetworkCache", targets: ["HJNetworkCache"]),
        .library(name: "HJNetworkDNS", targets: ["HJNetworkDNS"]),
        .library(name: "HJNetworkProtocol", targets: ["HJNetworkProtocol"]),
        .library(name: "HJNetworkDefault", targets: ["HJNetworkDefault"]),
        .library(name: "HJNetworkDownload", targets: ["HJNetworkDownload"]),
        .library(name: "HJNetworkRequest", targets: ["HJNetworkRequest"]),
        .library(name: "HJNetworkRetryRequest", targets: ["HJNetworkRetryRequest"]),
        .library(name: "HJNetworkUpload", targets: ["HJNetworkUpload"]),
        .library(name: "HJNetworkWebView", targets: ["HJNetworkWebView"]),
        .library(name: "HJNetworkWebViewIntercept", targets: ["HJNetworkWebViewIntercept"]),
    ],
    dependencies: [
        // AFNetworking 4.0.1 (archived upstream) with fixes: see its CHANGELOG. HJNetwork needs 4.0.4 for sending a stream again
        .package(url: "https://github.com/ObjectiveC-Lib/AFNetworking.git", from: "4.0.4"),
        .package(url: "https://github.com/ObjectiveC-Lib/HJCache.git", from: "3.1.0"),
        .package(url: "https://github.com/ObjectiveC-Lib/HJTask.git", from: "2.2.0"),
    ],
    targets: [
        // Umbrella header + Request + Cache
        .target(
            name: "HJNetwork",
            dependencies: ["HJNetworkRequest", "HJNetworkCache"],
            path: "HJNetwork",
            sources: ["SPM"],
            publicHeadersPath: "include/HJNetwork"
        ),
        subspec("Common", dependencies: [afNetworking], frameworks: ["CFNetwork", "Security"], privacyManifest: true),
        subspec("Cache", uses: ["Common"], dependencies: [hjCache]),
        subspec("DNS", uses: ["Common"]),
        subspec("Protocol", uses: ["Common"], dependencies: [afNetworking], frameworks: ["Security"], privateHeaders: ["Common/Internal"]),
        subspec("Default", uses: ["Common"], dependencies: [afNetworking], privateHeaders: ["Common/Internal"]),
        subspec("Download", uses: ["Common"], dependencies: [afNetworking], privateHeaders: ["Common/Internal"], privacyManifest: true),
        // Uses Cache when the app contains it, but does not depend on it
        subspec("Request", uses: ["Common"], dependencies: [afNetworking], privateHeaders: ["Request/Core", "Common/Internal"]),
        subspec("RetryRequest", uses: ["Request", "Common"], dependencies: [hjTask]),
        subspec("Upload", uses: ["Request", "Common"], dependencies: [hjTask], frameworks: ["UniformTypeIdentifiers"], privacyManifest: true),
        // Optional WebKit support for app-defined schemes.
        subspec("WebView", uses: ["Protocol", "Common"], dependencies: [afNetworking], frameworks: ["WebKit"]),
        // Private API of WebKit, only for apps that need it. No other target depends on it.
        subspec("WebViewIntercept", uses: ["Protocol", "Common"], dependencies: [afNetworking], frameworks: ["WebKit"]),
        // Tests: xcodebuild test -scheme HJNetwork-Package -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
        .target(name: "HJTestSupport", path: "Tests/HJTestSupport", linkerSettings: [.linkedFramework("Network"), .linkedFramework("Security")]),
        .testTarget(name: "HJNetworkCommonTests", dependencies: ["HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkCacheTests", dependencies: ["HJNetworkCache", "HJNetworkCommon", "HJTestSupport", hjCache]),
        .testTarget(name: "HJNetworkDNSTests", dependencies: ["HJNetworkDNS", "HJNetworkCommon", "HJTestSupport"]),
        .testTarget(name: "HJNetworkProtocolTests", dependencies: ["HJNetworkProtocol", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkWebViewTests", dependencies: ["HJNetworkWebView", "HJNetworkProtocol", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkWebViewInterceptTests", dependencies: ["HJNetworkWebViewIntercept", "HJNetworkProtocol", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkDefaultTests", dependencies: ["HJNetworkDefault", "HJNetworkDNS", "HJNetworkProtocol", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkDownloadTests", dependencies: ["HJNetworkDownload", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkRequestTests", dependencies: ["HJNetwork", "HJNetworkRequest", "HJNetworkCommon", "HJNetworkCache", "HJNetworkDownload", "HJTestSupport", afNetworking, hjCache]),
        // Without Cache
        .testTarget(name: "HJNetworkRequestOnlyTests", dependencies: ["HJNetworkRequest", "HJNetworkCommon", "HJTestSupport", afNetworking]),
        .testTarget(name: "HJNetworkRetryRequestTests", dependencies: ["HJNetworkRetryRequest", "HJNetworkRequest", "HJNetworkCommon", "HJTestSupport", afNetworking, hjTask]),
        .testTarget(name: "HJNetworkUploadTests", dependencies: ["HJNetworkUpload", "HJNetworkRequest", "HJNetworkCommon", "HJTestSupport", afNetworking, hjTask]),
    ]
)
