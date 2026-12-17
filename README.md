# HJNetwork

基于 AFNetworking 的 Objective-C 网络库：请求（单个 / 批量 / 链式）、重试、缓存、上传、下载、DNS 解析和 URLProtocol。

要求 iOS 15.0+，用 Xcode 27 编译和测试。

## 集成

### CocoaPods

```ruby
source 'https://github.com/ObjectiveC-Lib/Specs.git'
source 'https://cdn.cocoapods.org/'

pod 'HJNetwork'            # 默认包含 Request 和 Cache
pod 'HJNetwork/Upload'     # 其他模块按需添加，见下表
```

ObjectiveC-Lib/Specs 里有修复版 AFNetworking，HJNetwork 需要 4.0.3 或更高的 4.x 版本：官方 4.0.1 在新版 Xcode 下会报错
`Use of private header from outside its module: 'netinet6/in6.h'`。已有工程升级时执行 `pod update AFNetworking --repo-update`。

### Swift Package Manager

在 Xcode 中选择 File → Add Package Dependencies，输入仓库地址：

```
https://github.com/ObjectiveC-Lib/HJNetwork.git
```

或者写进 `Package.swift`：

```swift
dependencies: [
    .package(url: "https://github.com/ObjectiveC-Lib/HJNetwork.git", from: "3.0.0")
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "HJNetwork", package: "HJNetwork"),
        // 其他模块按需添加，见下表：
        .product(name: "HJNetworkUpload", package: "HJNetwork"),
    ])
]
```

> AFNetworking 已停止维护，4.0.1 引用的私有头文件 `<netinet6/in6.h>` 在新版 Xcode 下无法编译，所以 SPM 依赖的是
> [ObjectiveC-Lib/AFNetworking](https://github.com/ObjectiveC-Lib/AFNetworking) 4.0.3。它去掉了这个引用，还修复了重置 session 和上传进度的问题。
> 如果你的工程也通过 SPM 直接依赖 AFNetworking，请改用同一个地址，避免冲突。

### 模块

| SPM Product | CocoaPods | 内容 |
| --- | --- | --- |
| `HJNetwork` | `HJNetwork` | 总头文件 + Request + Cache |
| `HJNetworkRequest` | `HJNetwork/Request` | 单个、批量、链式请求。需要缓存响应时再加上 Cache |
| `HJNetworkRetryRequest` | `HJNetwork/RetryRequest` | 请求重试，依赖 HJTask |
| `HJNetworkUpload` | `HJNetwork/Upload` | 文件分块上传，依赖 HJTask |
| `HJNetworkDownload` | `HJNetwork/Download` | 文件下载 |
| `HJNetworkDefault` | `HJNetwork/Default` | `HJHTTPSessionManager` |
| `HJNetworkProtocol` | `HJNetwork/Protocol` | URLProtocol |
| `HJNetworkWebView` | `HJNetwork/WebView` | 通过 WebKit 公开 API 加载应用自定义 scheme |
| `HJNetworkWebViewIntercept` | `HJNetwork/WebViewIntercept` | 拦截 WKWebView 的 http、https 请求，用到私有 API，其他模块都不依赖它 |
| `HJNetworkDNS` | `HJNetwork/DNS` | DNS 解析 |
| `HJNetworkCache` | `HJNetwork/Cache` | 响应缓存，依赖 HJCache |
| `HJNetworkCommon` | `HJNetwork/Common` | 公共配置和工具 |

### 导入

Objective-C 中 SPM 和 CocoaPods 写法相同，总头文件会带上已添加的模块：

```objc
#import <HJNetwork/HJNetwork.h>
```

Swift 中，CocoaPods 只需 `import HJNetwork`；SPM 的每个 product 是单独的模块，需要分别导入：

```swift
import HJNetwork
import HJNetworkUpload
```

### WKWebView 自定义 scheme

添加 `HJNetwork/WebView`（SPM 为 `HJNetworkWebView`）后，可以通过 WebKit 公开的 `WKURLSchemeHandler` 将应用定义的 scheme 交给 `HJURLProtocol`。请在主线程为每个新的 WebView 配置 handler。

```objc
[HJProtocolManager registerCustomScheme:@"myapp" selector:@selector(answerPage)];
WKWebView.customSchemeEnabled = YES;
[WKWebView registerCustomScheme:@"myapp"];

WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
[WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:MyURLProtocol.class];
WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:configuration];
```

`MyURLProtocol` 是实现 `answerPage` 的 `HJURLProtocol` 子类。对 http、https 等内置 scheme 调用 `registerCustomScheme:` 会返回 `NO`。修改登记只影响新配置，已有 WebView 继续使用创建时的 handler。

### 拦截 WKWebView 的 http、https 请求

WebKit 没有公开的方法拦截 http、https，需要用到私有 API，有 App Store 审核被拒的风险，所以放在单独的模块 `HJNetwork/WebViewIntercept`（SPM 为 `HJNetworkWebViewIntercept`）里。不添加它，App 里就没有这些代码。添加后在主线程手动开启，对所有 WebView 生效：

```objc
[HJProtocolManager registerProtocol:[MyURLProtocol class]];
BOOL supported = [WKWebView registerHTTPInterceptForScheme:@"https"]; // 系统不支持时返回 NO
```

拦截期间，网页 POST 请求的 body 会丢失。用 `unregisterHTTPInterceptForScheme:` 关闭。

## 升级

从 2.x 升级到 3.0 有不兼容的改动，见 [CHANGELOG](CHANGELOG.md) 的升级说明。

## 测试

测试只连本机的服务器，不需要外网：

```bash
xcodebuild test -scheme HJNetwork-Package -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

推送到 `master` 或提交 PR 时，GitHub Actions 会运行这些测试（Debug 和 Release）、示例和 `pod lib lint`，并检查编译警告，见 [ci.yml](.github/workflows/ci.yml)。

## 示例工程

示例不需要联网：请求发往 App 内置的本地服务器 `DMDemoServer`，两个工程共用一份代码。

- `Example/`：Objective-C（iOS 15+），通过 CocoaPods 集成（先 `pod install`，再打开 `HJNetworkDemo.xcworkspace`）。演示请求、重试、上传、断点下载、域名映射、图片和网页，结果显示在界面的日志里；`HJNetworkDemoUITests` 会逐个运行并检查结果。
- `Example-Swift/`：SwiftUI（iOS 17+），通过 Swift Package Manager 引用本仓库根目录的包，直接打开 `HJNetworkDemo.xcodeproj` 即可。演示基本请求、缓存、批量 / 链式请求、断点下载、失败重试、分片上传和域名映射；Agent 配置和请求类的写法见 `Examples/DemoRequest.swift`。

## License

MIT，见 [LICENSE](LICENSE)。
