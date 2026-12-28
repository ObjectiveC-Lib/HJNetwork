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

ObjectiveC-Lib/Specs 里有修复版 AFNetworking，HJNetwork 需要 4.0.4 或更高的 4.x 版本：官方 4.0.1 在新版 Xcode 下会报错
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
> [ObjectiveC-Lib/AFNetworking](https://github.com/ObjectiveC-Lib/AFNetworking) 4.0.4。它去掉了这个引用，还修复了重置 session、上传进度和重新发送数据流的问题。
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

WebKit 没有公开的方法拦截 http、https，需要用到私有 API，有 App Store 审核被拒的风险，且随时可能随 iOS 版本更新失效，所以放在单独的模块 `HJNetwork/WebViewIntercept`（SPM 为 `HJNetworkWebViewIntercept`）里。不添加它，App 里就没有这些代码。添加后在主线程手动开启，对所有 WebView 生效：

```objc
[HJProtocolManager registerProtocol:[MyURLProtocol class]];
BOOL supported = [WKWebView registerHTTPInterceptForScheme:@"https"]; // 系统不支持时返回 NO
```

拦截期间，网页 POST 请求的 body 会丢失。用 `unregisterHTTPInterceptForScheme:` 关闭。

### `HJURLProtocol` 与系统的差异

经过 `HJURLProtocol` 的请求，App 在会话代理的重定向方法里传 `nil` 拒绝跳转时，任务以 `NSCocoaErrorDomain` 3072（已取消）失败。不经过它时，系统会返回那个 3xx 响应。

### HTTPDNS 与 HTTPS IP 直连限制说明

使用 `HJDNSResolveManager`（或自定义 `dnsNodeBlock`）将域名替换为 IP 直连时：

- **Cookie 隔离**：库会自动按原始逻辑域名读写对应会话的 `HTTPCookieStorage`（覆盖 `HJURLProtocol`、`HJHTTPSessionManager`、`HJDownloadSessionManager`、`HJNetworkAgent`），防止同 IP 下多个域名互相串用 Cookie。是否发送、保存带 `Secure` 的 Cookie 按实际连接判断：`https` 地址映射到 `http` 节点时不发送。
- **系统的 URL 缓存**：换成节点地址的请求不读 `NSURLCache`，因为系统只按 URL 缓存，同一个节点上的不同域名会读到对方的响应。`HJHTTPSessionManager`、`HJDownloadSessionManager` 和 `HJNetworkAgent` 把响应按原地址存进会话的 `URLCache`，缓存策略是 `NSURLRequestReturnCacheDataDontLoad` 的请求可以读到，这时 `response.URL` 是节点地址。会跳转的旧地址、`HEAD` 请求、带 `Vary: *` 的响应和没有内容的响应（例如 304）除外；`Vary` 指定的请求头和保存时不同时，系统仍会联网，连接原地址。需要直接使用缓存时用 `HJBaseRequest` 的 `cacheTimeInSeconds`，它按原地址缓存。
- **`HJURLProtocol` 与 URL 缓存**：任务的 `currentRequest.URL` 是节点地址（重定向后除外，这时是原域名的地址），系统把响应存在这个地址下。经过 `HJURLProtocol` 的请求不使用这些内容，所以 `NSURLRequestReturnCacheDataDontLoad` 的请求读不到之前经过节点取得的响应，会失败。直接请求节点地址时，不论是否经过 `HJURLProtocol`，只要用同一个 `URLCache`，就可能读到某个域名的响应，应使用另一个 `URLCache`。
- **`http://a.test@1.2.3.4/path` 写法**：表示连接这个 IP、`Host` 用 `a.test`。这种请求不读写系统的 URL 缓存，每次都联网；缓存策略是 `NSURLRequestReturnCacheDataDontLoad` 时会失败。如果 App 不使用 DNS 请求过同一个地址，`HJHTTPSessionManager`、`HJDownloadSessionManager` 和 `HJNetworkAgent` 的这种请求可能读到那时保存的内容。地址里没有用户名、`dnsNodeBlock` 只指定另一个 `host` 时也一样，经过 `HJURLProtocol` 时也可能读到。带密码的 `user:password@host` 是普通的登录信息，不受影响。已知限制：`HJHTTPSessionManager`、`HJDownloadSessionManager` 和 `HJNetworkAgent` 从 `http://a.test@1.2.3.4/path` 跳到同一个 IP 的 `http://b.test@1.2.3.4/path` 时，仍发送 `Host: a.test`。
- **App 自己设置的 `Host`**：优先于节点的 `host`，在同一个服务器内跳转后保留，跳到其他域名、服务器、端口或协议时去掉。在重定向方法里把地址改到其他服务器时，要同时去掉或修改 `Host`。`https` 的证书也按它校验。直接请求 IP（`http://1.2.3.4/path`）时有两点和系统相同：系统只按 URL 缓存，`Host` 不同的请求可能读到对方的响应；`HJURLProtocol` 的 `dnsNodeBlock` 对这个地址返回 `nil` 时，跳到其他服务器也会带上这个 `Host`。
- **升级后清理缓存**：从 2.x 升级后，第一次启动时调用一次 `[NSURLCache.sharedURLCache removeAllCachedResponses]`，自己设置的 `URLCache` 也一样，清掉旧版本存下的内容。
- **节点地址**：必须是带主机名的 `http`、`https` 地址，例如 `https://1.2.3.4/path`，否则按原地址请求并输出日志。
- **断点续传**：`resumableDownloadPath` 的断点只在节点不变时使用，换了节点就从头下载。`HJDownloadSessionManager` 在服务器返回强 `ETag` 时，换了节点也能续传。
- **HTTPS SNI 协议限制**：URLSession 连接字面 IP 时无法将原始逻辑域名写入 TLS SNI 扩展。在多租户 CDN / 虚拟主机依赖 SNI 选择证书的场景下，服务端可能返回默认或不匹配证书导致 TLS 校验失败。仅在独立 IP / 专用证书场景下使用 HTTPS IP 直连，或将映射目标配置为可解析的备用域名。

## App 扩展

所有模块都没有用到扩展里禁止的 API，可以在 `APPLICATION_EXTENSION_API_ONLY` 打开时编译。默认的缓存和临时文件在各进程自己的沙盒里，互不影响。自己把路径指到 App Group 的共享目录时要注意：

- **缓存**：App 和扩展共用一个目录时，每个进程都用 `cacheWithPath:multiProcess:` 并传 `YES`。一个进程写入、删除或清空后，另一个就能读到，内存里的旧响应也不再返回。用 `cacheWithPath:` 时，一个目录同时只能由一个进程使用。
- **断点下载**：App 和扩展可以用同一个 `cachePath`，各写各的文件，互不影响，但中断后只保留其中一个的进度。只有一种情况会失败、需要重试：续传的请求还没收到响应，另一个进程就已经下载完或删除了这个文件。用不同的 `cachePath` 可以完全避免。
- **重试和上传**：配置的 `allowBackground` 为 `YES` 时，请求扩展的系统界面关闭后，任务可以继续运行一段时间（重试默认 `YES`，上传默认 `NO`）。时间由系统决定，用完时任务会被取消。大文件请用后台 `NSURLSession`。

```objc
NSURL *group = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:@"group.example"];
config.cacheStorage = [HJNetworkCache cacheWithPath:[group.path stringByAppendingPathComponent:@"Library/Caches/HJNetworkCache"] multiProcess:YES];
```

扩展可用的内存很少，超出后会被系统直接结束，没有回调。在 iPhone 17 Pro（iOS 27.3）上，示例里的操作扩展启动后只剩约 13 MB。因此在扩展里，`HJNetworkCache` 的 `memoryCostLimit` 默认是 2 MB，上传的 `maxConcurrentFragmentCount` 默认是 2。上传大文件时要打开 `fragmentEnable`，并用 `HJUploadInputStream` 边读边发，不要用 `fetchData`：请求结束后，系统会晚一点才释放分片的数据，服务器响应很快时会超出内存，调小 `fragmentSize` 也没有用。

```objc
- (AFConstructingBlock)constructingBodyBlock {
    HJUploadFileFragment *fragment = self.fragment;
    return ^(id<AFMultipartFormData> formData) {
        HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:fragment];
        [formData appendPartWithInputStream:stream name:@"file" fileName:fragment.block.name
                                     length:(int64_t)fragment.size mimeType:@"application/octet-stream"];
    };
}
```

打开 `cryptoEnable` 时，`length` 用 `cryptoSize`。

要让 App 和扩展读到对方缓存的响应，两边的请求也要相同：

- `networkAgent` 的类名相同，App 和扩展的 `CFBundleShortVersionString` 相同。Swift 的类名带有模块名，两边不同，要用 `@objc(名字)` 指定。
- 默认的 `User-Agent` 带有 App 或扩展的名字，两边不同。响应与它无关时，重写 `cacheFileNameFilterForRequestHeaders:` 去掉 `user-agent`，或者两边设置相同的值。

缓存先写内存，再在后台写磁盘。扩展的工作一结束就可能被系统结束，所以结束前先调用 `totalCost`（Swift 是 `totalCost()`，漏写括号不会执行），它等之前的写入都完成才返回。

App 挂起时如果还占着共享目录里的文件锁，会被系统终止（`0xdead10cc`）。HJCache 在后台读写共享目录时会申请后台时间来避开，但不能完全保证，没有必要时不要把缓存放在共享目录。断点下载不使用文件锁。

两个示例都有四种扩展，每种都和 App 共用缓存，并重试一个请求、分片上传一个文件，结果显示在 App 的日志里：

| 扩展 | 系统要求 | 怎么运行 |
| --- | --- | --- |
| 自定义扩展（ExtensionFoundation） | iOS 26 | 点按钮，App 直接启动它 |
| 操作扩展 | 示例的最低版本 | 点按钮，在分享面板里选“HJNetwork 扩展” |
| 小组件 | iOS 17 | 先放到主屏幕，再点按钮刷新 |
| 通知扩展 | 示例的最低版本 | 真机上点按钮后，向 App 发送带 `"mutable-content": 1` 的推送，需要付费的开发者账号。模拟器的 `simctl push` 不会启动通知扩展，所以在模拟器上由 App 直接运行它的代码 |

两个示例的 Bundle ID 相同，后安装的会替换先安装的。在真机上运行时，要把 Bundle ID 和 App Group 改成自己的。

## 升级

从 2.x 升级到 3.0 有不兼容的改动，见 [CHANGELOG](CHANGELOG.md) 的升级说明。

## 测试

测试只连本机的服务器，不需要外网：

```bash
xcodebuild test -scheme HJNetwork-Package -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

推送到 `master` 或提交 PR 时，GitHub Actions 会运行这些测试（Debug、Release 和 Thread Sanitizer）、示例和 `pod lib lint`，并检查编译警告、每个测试类都运行过，见 [ci.yml](.github/workflows/ci.yml)。Thread Sanitizer 的运行库偶尔会自己崩溃（`MetaMap::AllocBlock`）。只有确认失败全部由它引起时，CI 才会重跑全部测试，最多两次，见 [check-tsan-crash.sh](.github/check-tsan-crash.sh)。

## 示例工程

示例不需要联网：请求发往 App 内置的本地服务器 `DMDemoServer`，两个工程共用一份代码。

两个示例都使用本地的 AFNetworking、HJCache 和 HJTask 代码，需要把这三个仓库克隆到 HJNetwork 的同级目录：

```
AFNetworking/
HJCache/
HJNetwork/
HJTask/
```

- `Example/`：Objective-C（iOS 15+），通过 CocoaPods 集成（先 `pod install`，再打开 `HJNetworkDemo.xcworkspace`）。演示请求、重试、上传、断点下载、域名映射、图片、网页和 App 扩展，结果显示在界面的日志里；`HJNetworkDemoUITests` 会逐个运行并检查结果。
- `Example-Swift/`：SwiftUI（iOS 17+），通过 Swift Package Manager 引用本仓库根目录的包。打开 `HJNetworkDemo.xcworkspace`，它包含本地的 AFNetworking、HJCache 和 HJTask。演示基本请求、缓存、批量 / 链式请求、断点下载、失败重试、分片上传、域名映射和 App 扩展；`HJNetworkDemoUITests` 检查四种扩展。Agent 配置和请求类的写法见 `Examples/DemoRequest.swift`。

## License

MIT，见 [LICENSE](LICENSE)。
