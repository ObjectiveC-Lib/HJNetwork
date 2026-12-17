# 更新记录

## 3.0.0（未发布）

从 2.1.19 升级时，先看「升级说明」，大部分改动集中在删除旧接口和修正错误的默认行为。

### 升级说明

#### 环境和依赖

- 最低系统版本从 iOS 9 提高到 iOS 15。
- AFNetworking 使用 [ObjectiveC-Lib/AFNetworking](https://github.com/ObjectiveC-Lib/AFNetworking) 4.0.3，HJTask 需要 2.0。用 CocoaPods 时先执行 `pod update AFNetworking --repo-update`。
- 新增 Swift Package Manager 支持，每个 subspec 对应一个 product。
- `Request` 不再依赖 `Cache`。`pod 'HJNetwork'` 和 SPM 的 `HJNetwork` 仍然同时包含两者，不用改。只添加了 `HJNetwork/Request`、`HJNetwork/RetryRequest` 或 `HJNetwork/Upload`，又重写了 `cacheTimeInSeconds` 时，要再加上 `HJNetwork/Cache`（SPM：`HJNetworkCache`），否则响应不会缓存，打开日志时会有提示。
- `Default` 不再依赖 `Protocol`，`HJHTTPSessionManager.h` 也不再引入 `HJProtocol.h`。两个都用到时，要再加上 `HJNetwork/Protocol`（SPM：`HJNetworkProtocol`）并自己引入。

#### 删除和改名

| 以前 | 现在 |
| --- | --- |
| subspec `AFURLConnection`、`AFHTTPRequestOperation` 系列 | 已删除，用 `AFHTTPSessionManager` |
| 旧 Operation 的 `pause`、`NSOperation` 依赖和队列、`setShouldExecuteAsBackgroundTaskWithExpirationHandler:`、`batchOfRequestOperations:…` | 已删除，没有一对一的替代。下载可以取消后用相同的 `cachePath` 和 `shouldResume:YES` 继续；多个请求用 `HJBatchRequest` 或 `HJChainRequest`；后台任务用 `UIApplication` 的 `beginBackgroundTaskWithExpirationHandler:` |
| `HJHTTPOperationManager` | `HJHTTPSessionManager` |
| `HJDownloadOperation`、`HJDownloadOperationManager` | `HJDownloadSessionManager` |
| `+[HJNetworkConfig sharedConfig]` | `+[HJNetworkConfig config]`，每次返回新实例，需要共用时自己保存 |
| `HJNetworkConfig.connectionAuthenticationChallengeHandler` | `sessionAuthenticationChallengeHandler` |
| `HJURLConnectionAuthenticationChallengeBlock` | 已删除，用 `HJURLSessionTaskAuthenticationChallengeBlock`，参数不同 |
| `+[HJDNSResolveManager sharedManager]` | `+[HJDNSResolveManager manager]`，每次返回新实例，需要共用时自己保存 |
| `HJCredentialsManager` | 已删除，库里没有用到。登记证书用 `HJCredentialChallenge` 或 `trustedCertificateFingerprints` |
| `WKWebView+CustomScheme`（在 `Protocol` 里） | App 自定义的 scheme 用模块 `HJNetwork/WebView`（SPM：`HJNetworkWebView`），只用公开 API。拦截 http、https 用模块 `HJNetwork/WebViewIntercept`（SPM：`HJNetworkWebViewIntercept`） |
| `HJRequestCacheErrorSensitiveDataMismatch` | 已删除。每个账户有自己的缓存，`cacheSensitiveData` 不同时返回 `HJRequestCacheErrorInvalidMetadata`，表示没有缓存 |
| `HJNetworkPrivate.h` | 改为内部头文件。`resetURLSessionManager`、`incompleteDownloadTempCacheFolder` 移到 `HJNetworkAgent.h` |
| `HJNetworkPrivate.h` 里的 `toggleAccessoriesWillStartCallBack`、`toggleAccessoriesWillStopCallBack`、`toggleAccessoriesDidStopCallBack`、`cacheBasePath` | 已删除。accessory 由库自动调用，不用自己触发；`cacheBasePath` 以前只有声明，没有实现 |
| `HJNSStringAvailable`，`HJNetworkUtils` 的 `addDoNotBackupAttribute:`、`stringByURLDecode:`、`containsOfString:originalStr:` | 已删除，用系统方法，例如 `stringByRemovingPercentEncoding` |
| `HJFileManager`（在 `Common` 里） | 移到 `Upload` 模块，类名不变。没有用 `Upload` 时改用 `NSFileManager` |
| `HJRequestCacheErrorDomain`（在 `HJNetworkConfig.h` 里） | 移到 `HJBaseRequest.h`，名字和值不变 |
| 宏 `dispatch_request_main_async_safe` | 已删除，库里没有用到。用 `dispatch_async(dispatch_get_main_queue(), …)` |
| `HJRetryRequestCreateId`、`HJFileMD5CFString` | 已删除。后者用 `HJFileMD5String` |
| `HJRetryRequestSource` 的 `progress`、`completion`、`callbackInfo`、`error`、复制和归档 | 已删除，结果从 `HJRetryRequestManager` 或 `HJTaskManager` 的回调里取。`status` 改为只读 |
| `HJRetryRequestKeyInvalid` | 已删除，直接和 `nil` 比较。`HJRetryRequestKey` 不再是可选类型，Swift 中要去掉可选值的处理 |
| `HJUploadKeyInvalid` | 已删除，直接和 `nil` 比较。`HJUploadKey` 不再是可选类型，Swift 中要去掉可选值的处理 |
| `HJUploadKeyDomainError` | 已删除，库里没有用到。在 `preprocess` 里设置错误时用 App 自己的 domain |
| `HJStringMD5String`、`HJDataMD5String` | 已删除，用 `HJNetworkMD5String`、`HJNetworkMD5Data`（在 `HJNetworkUtility.h`） |
| `HJFileCreateId`、`HJErrorWithUnderlyingError` | 改为内部函数 |
| `HJUploadFileBasic` 的 `progress`、`completion` | 已删除，从 `HJUploadManager` 的回调里取 |
| `+[NSURLSessionConfiguration sharedProtocolConfig:]` | `+[HJProtocolManager configurationWithProtocol:]`，每次返回新的配置 |
| `+[HJHTTPSessionManager protocolManager]` | 已删除。把 `[HJProtocolManager sharedManager].sessionConfiguration` 设给 `HJNetworkConfig.sessionConfiguration`，再用 `+manager:` 创建 |
| `[[HJProtocolManager alloc] init]` | 不能再自己创建，用 `sharedManager` |
| `HJSessionAuthenticationChallengeBlock`、`HJSessionTaskDidFinishCollectingMetricsBlock` | `HJURLSessionTaskAuthenticationChallengeBlock`、`HJURLSessionTaskDidFinishCollectingMetricsBlock`，参数不变 |
| `HJCustomScheme`、`HJURLSessionDemux`、`HJCanonicalRequest.h`、`HJCacheStoragePolicy.h` | 改为内部类型。登记 scheme 用 `HJProtocolManager` |
| `HJDNSMap` | 改为内部类型，用 `HJDNSResolveManager` |
| `HJBatchRequestAgent`、`HJChainRequestAgent` | 已删除。批量和链式请求在执行期间不会被释放，不用另外保存 |

`HJUploadFileBasic.h` 不再引入 `CommonCrypto` 和 `MobileCoreServices`。如果升级后提示找不到 `CC_MD5` 等符号，在用到的文件里自己引入 `<CommonCrypto/CommonDigest.h>`。

#### 需要检查的行为变化

**证书**

- IP 直连时按 Host 请求头里的域名校验。以前只要证书名字和某个根 CA 相同就会放行。
- 自签名证书需要登记才会信任，见 `HJCredentialChallenge.h`。只想对部分请求生效时，用 `HJNetworkConfig.trustedCertificateFingerprints`。
- `HJNetworkConfig.securityPolicy` 现在会生效。自己写证书回调时，要用带 `securityPolicy` 参数的方法。
- 手动安装的抓包根证书需要打开 `proxyEnable` 才会信任，Debug 和 Release 下都有效。
- 证书错误会返回系统的具体错误码，例如 -1202。
- `sessionAuthenticationChallengeHandler` 返回无效的值，或返回 `nil` 又没有调用 `completionHandler` 时，按拒绝处理，返回无效值时还会输出日志。以前请求会一直等到超时。所有模块的规则相同，见 `HJNetworkConfig.h`。

**请求**

- `sharedAgent` 每个子类各有一个实例，`cancelAllRequests` 只取消自己的请求。
- `stop` 之后一定走失败回调，错误码是 `NSURLErrorCancelled`。
- 同一个请求没结束就再次 `start`，前一次的结果不再回调。
- 在 accessory 的 `requestWillStart:` 里调用 `stop` 会取消这次请求，并走失败回调。以前会被忽略。
- 批量和链式请求在执行中调用 `stop`，会走一次失败回调，`error` 的错误码是 `NSURLErrorCancelled`。以前没有任何回调。需要注意：
  - accessory 的 `willStop`、`didStop` 在 `stop` 里立刻调用，delegate 和失败 block 随后在主线程调用。
  - `stop` 之后马上再次 `start`，只回调新的一次。已经结束时调用 `stop` 不回调。
- 链式请求结束后可以添加新的请求再 `start`，只执行新加的请求，`requestArray` 也只包含它们。没有新请求时再次回调上一次的结果。以前再次 `start` 没有任何回调。
- `HJChainRequest.requestArray` 返回不可变的副本，不再标 `nullable`，Swift 中要去掉可选值的处理。
- `startWithWillStart:willStop:success:failure:didStop:` 的 block 只对这一次 `start` 有效。
- `HJRequestAccessory`、`animatingView`、`animatingText` 标了 `nullable`，Swift 中需要处理可选值。
- 命中缓存时，accessory 的 `willStart`、`willStop`、`didStop` 也会调用。
- 设置了缓存时间的请求，`start` 在后台读缓存，不再卡住当前线程。请求的参数在 `start` 返回前就已确定。需要注意：
  - `start` 返回后还不知道是否命中，`isDataFromCache` 和响应内容要在回调里读取。
  - 读缓存期间 `requestTask` 为 nil，命中缓存时一直为 nil；`isExecuting` 为 YES。
  - 同时开始的多个请求都命中缓存时，回调顺序不一定是开始的顺序。
  - `start` 不再调用 `loadCacheWithError:`，没有命中时也不再调用 `startWithoutCache`。重写过这两个方法的子类需要调整。
- `requestTask`、`currentRequest`、`originalRequest`、`response` 标为 `nullable`，在 Swift 中变为可选值。
- `dnsNodeBlock` 返回无效地址时按原地址请求，以前直接失败。
- 缓存键按 URL、HTTP 方法、请求头、请求体和 `cacheSensitiveData` 计算，旧请求缓存会失效一次。使用 DNS 时按原地址计算，换节点不影响缓存。
- 时间戳、随机数、签名等每次都变的请求头会让缓存无法命中，重写 `cacheFileNameFilterForRequestHeaders:` 把它们去掉。
- 会话里有这个地址的 Cookie 时，要能分清账户才会缓存：在 `cacheSensitiveData` 里返回账户标识，或者请求带 `Authorization` 请求头。否则不读也不写缓存，并输出日志。
- 下面的响应不缓存：
  - 请求或响应带 `Cache-Control: no-store`，或响应带 `Cache-Control: no-cache`。
  - 响应带 `Vary: *`。
  - 响应带 `Set-Cookie`，又分不清账户。
  - 发生过重定向，最终地址和请求的地址不同。
  - 请求体是表单上传（`constructingBodyBlock`）或数据流。
- 请求带 `Cache-Control: no-cache` 时不读缓存，但会保存新的响应。
- `buildCustomUrlRequest` 返回的请求按实际内容参与缓存。请求体按字节比较，Swift 中生成 JSON 时要用 `.sortedKeys`，否则重启后顺序会变。
- `saveResponseDataToCacheFile:` 只在响应可以缓存时调用，以前每次成功都会调用。
- 请求下载先写到临时文件，成功后原子替换目标。取消、下载失败或落盘失败时保留原有目标文件。
- 断点下载（`HJDownloadSessionManager`）按服务器返回的标识续传，并校验响应范围和最终文件长度。升级前的断点会从头下载。
  - 有强 ETag 时，地址相同就可以续传，请求头、Cookie、DNS 节点和重定向后的地址都可以变。
  - 只有 `Last-Modified` 时，请求头也要相同，并且会话里没有这个地址的 Cookie。
  - 两者都没有时从头下载。
- `HJRequest` 的断点下载在请求头变化后从头下载，例如换了 token。
- `HJRetryRequest` 默认只重试幂等 HTTP 方法的暂时性错误。只有服务端能保证重复提交安全时，才通过 `shouldRetryBlock` 为 POST 等方法启用重试。

**缓存**

- 内存缓存默认最多 20 MB、1000 条。磁盘格式不变。
- `HJNetworkCache` 不再公开 `memoryCache` 和 `diskCache`。设置上限改用 `memoryCostLimit`、`memoryCountLimit`、`diskCostLimit`，读写用 `HJNetworkCache` 的方法。
- `HJBaseRequest` 的 `networkCache` 返回 `id<HJNetworkCacheStorage>`。ObjC 子类返回 `HJNetworkCache *` 的写法不用改，Swift 子类改为 `override func networkCache() -> (any HJNetworkCacheStorage)?`。
- `HJNetworkCache.h` 不再引入 `HJCache.h`。自己用到 `HJMemoryCache`、`HJDiskCache` 等类时，需要另外引入 `<HJCache/HJCache.h>`。
- `Cache` 模块现在依赖 `Common`。

**文件**

- `HJFileManager` 移动文件时，目标已存在会返回 `NO` 并保留源文件。需要覆盖时传 `overwrite:YES`。
- `HJFileManager` 不再抛异常：源文件不存在、内容为 `nil` 或类型不支持时返回 `NO` 和 `NSError`。路径为 `nil` 或空也按失败处理。
- `HJFileManager` 可能返回空值的方法标了 `nullable`，Swift 中需要处理可选值。

**配置**

- `HJNetworkConfig.h` 写明了每个属性什么时候生效。`sessionConfiguration`、`sessionAuthenticationChallengeHandler`、`collectingMetricsBlock` 在创建管理器时读取，之后修改不影响已有的管理器；`HJNetworkAgent` 可以调用 `resetURLSessionManager` 换用新设置。
- `baseUrl`、`cdnUrl` 和上面两个 block 标了 `nullable`，Swift 中需要处理可选值。
- `HJUrlFilterProtocol`、`urlFilters`、`addUrlFilter:`、`clearUrlFilter` 移到 `Request` 模块的 `HJNetworkConfig+UrlFilter.h`。引入 `HJNetwork.h` 或 `HJRequest.h` 的代码不用改。

**日志、统计和错误码**

- 日志统一由 `HJNetworkLog.enabled` 控制，Debug 默认打开，Release 默认关闭。线上要看日志时，除了 `debugLogEnabled` 还要打开它。
- `HJNetworkMetrics` 的属性改为只读，可能为空的标了 `nullable`。`HJDNSNode.url` 也标了 `nullable`。
- 请求和下载的错误码改为带类型的枚举。ObjC 的常量名和值不变，Swift 中写成 `HJRequestValidationError.invalidStatusCode`、`HJRequestCacheError.expired`。

**DNS**

- 拉取远程映射失败时传 `nil` 会保留上一次的映射，要清空请传 `@{}`。
- 失败的地址 5 分钟后会重新尝试，用 `recoveryInterval` 修改，0 表示不恢复。
- `autoFetchInterval` 为 0 表示关闭自动拉取。
- 映射里的大小写、末尾的 `/` 和默认端口（https 的 443、http 的 80）不再影响匹配。以前因此没有生效的映射，升级后会生效。
- 地址必须带 scheme，例如 `https://203.0.113.1`。写法不对的 key 和地址会被忽略，并输出日志。
- 远程映射里写法不对的条目不再覆盖默认映射。空数组表示关闭这个域名的映射。
- `setDefaultDNS:` 传 `@{}` 会清空默认映射，以前会被忽略。
- `debug` 的日志也由 `HJNetworkLog.enabled` 控制。
- `HJDNSDictionary` 的值改为字符串数组，`HJDNSRemoteDictBlock` 的第二个参数不再为空。Swift 中类型变为 `[String: [String]]`，调用时去掉 `?`。

**Protocol 和 WebView**

- 没有设置证书 handler 时，和其他请求使用同一套证书规则。
- 请求头带 `Cache-Control: no-store` 时，响应不再缓存。
- `sessionConfiguration` 设置时会复制，读取时返回副本。修改后要重新设置才生效。
- App 用 `+[HJURLProtocol setDelegate:]` 设置的 delegate 不会再被 `HJProtocolManager` 替换。设为 `nil` 恢复使用 `HJProtocolManager` 的设置。
- 调试日志除了 `debugLogEnabled`，还要打开 `HJNetworkLog.enabled`。日志不再写到 stderr。
- `HJURLProtocolDelegate` 证书回调里的 `credential` 标了 `nullable`，Swift 中类型变为可选值。
- App 自定义的 scheme 改用公开的 `WKURLSchemeHandler`：先设置 `WKWebView.customSchemeEnabled = YES`，登记 scheme，再在创建 WebView 之前调用 `configureCustomSchemesInConfiguration:protocolClass:`。
- 拦截 http、https 仍然要用私有 API，放在单独的模块里，默认不开启。添加 `HJNetwork/WebViewIntercept` 后调用 `registerHTTPInterceptForScheme:`。`+registerCustomScheme:` 对 http、https 返回 `NO`。

**下载**

- 4xx、5xx 的内容不再写进目标文件，而是返回错误。目录永远不会被覆盖。
- `completionHandler` 的 `responseObject` 是文件路径。
- 续传下载会要求服务器不压缩。服务器上的文件变了就从头下载。
- 使用 DNS 时，请求自己带的 Host 请求头优先，和 `HJHTTPSessionManager` 一致。以前会被替换。
- `afDownloadTasks`、`task`、`cachePath` 改为只读，`HJDownloadSessionTask` 不能自己创建。
- Swift 中 `downloadTaskBreakPoints` 返回非可选值，要去掉 `guard let`。

**重试和上传**

- 只重试连接类错误和 408、425、429、5xx。需要其他规则时设置 `shouldRetryBlock`。
- `HJRetryRequestManager` 的 `requestProgress` 现在也会收到上传进度，以前只有下载进度。请求自己设置的进度回调也会调用，以前下载进度的回调会被替换。
- 上传在 `preprocess` 里报错时不重试。
- 一个文件最多同时上传 6 个分片，用 `maxConcurrentFragmentCount` 修改。
- `maxConcurrentCount` 只和设置相同的上传一起计算，不影响其他上传。
- `fetchData` 每次从文件读取，文件不能读取时返回 `nil`，Swift 中需要处理。
- 空文件会发送一个空的分片。文件在上传前变了会返回失败。
- 上传的 config 在创建时读取，之后修改只影响新的上传。以前会影响正在进行的上传。
- `HJUploadFileSource`、`HJUploadFileBlock`、`HJUploadFileFragment` 的属性改为只读。仍然可以设置的有：`status`、`error`、`callbackInfo`、`requestUrl`，以及 source 的 `config`、`preprocess`、`request`。
- 复制和归档不再计算 MD5，以前会把整个文件读一遍。已经算过的会保留。
- `fileType` 按系统的文件类型判断，HEIC、TIF、M4V、M4A、AAC 等不再是 `HJFileTypeUnknown`。
- 上传请求自己设置的 `uploadProgressBlock` 也会调用，以前会被替换。
- `+[HJUploadConfig defaultConfig]` 用子类调用时返回子类的实例。
- `HJUploadFileFragment.block` 标了 `nullable`。`HJUploadFileBasic.h` 不再引入 `HJNetworkUtility.h`。
- 复制 `HJUploadFileSource` 得到独立的上传，有自己的 `sourceId`。
- `HJUploadContentTypeForPathExtension` 的参数是扩展名，不是路径。

### 新增

- `HJNetworkLog`：日志总开关，`handler` 可以把日志写进 App 自己的日志系统。
- `HJNetworkConfig.trustedCertificateFingerprints`：只对一个配置生效的登记证书。
- `HJCoreRequest.networkAgent`：单个请求可以指定用哪个 `HJNetworkAgent`，不用新建子类。
- `HJBatchRequest.error`、`HJChainRequest.error`：失败的原因，可以区分取消和请求出错。
- `HJNetworkConfig.cacheStorage`：给一个 agent 的所有请求指定响应缓存，不用重写 `networkCache`。
- `HJBaseRequest` 的 `cacheFileNameFilterForRequestHeaders:`：决定哪些请求头用来区分缓存。
- `HJNetworkCacheStorage` 协议：实现两个方法就可以把响应存到自己的存储里。
- `+[HJNetworkCache cacheWithPath:]` 和 `HJBaseRequest` 的 `networkCache`：例如给每个用户单独的缓存。
- `HJRetryPolicy`：重试和上传共用的重试规则。
- `HJRetryRequestManager` 可以创建实例，每个实例有自己的 `maxConcurrentCount` 和 `callbackQueue`，用 `cancelAllRequests` 一起取消。类方法的用法不变。
- `HJUploadManager` 可以创建实例，每个实例有自己的 `callbackQueue`，并发数分开计算，用 `cancelAllUpload` 一起取消。类方法的用法不变。
- `HJDNSResolveManager.recoveryInterval`。
- 重试和上传的 `shouldRetryBlock`，上传的 `maxConcurrentFragmentCount`。
- `HJUploadFileSource` 可以归档，应用重启后只传剩下的分片。
- 每个模块都有不依赖外网的测试，见 `Tests/`。GitHub Actions 会自动运行测试、示例和 `pod lib lint`。
- 两个示例工程都不再需要联网，请求发往 App 内置的本地服务器；Objective-C 示例把结果显示在界面上，并去掉了 WCDB 和本机路径的依赖。

### 修复

- **Common**：证书回调没有给出有效结果时，请求一直等到超时；`HJNetworkConfig` 循环引用，多线程修改连接设置时的数据竞争；`HJFileManager` 写入失败、删除 `nil` 路径也返回成功；`HJRetryPolicy` 多线程读取剩余次数时的数据竞争。
- **Cache**：写入后立刻读取读不到；清空后旧数据重新写回；内容相同的响应共用附加信息；读取要等待排队中的写入和清空，也要等待其他缓存写完。
- **Request**：`buildCustomUrlRequest` 和 PATCH 请求没有上传进度；调用 `resetURLSessionManager` 时，其他线程正好在发请求会崩溃；`start` 在当前线程读缓存，缓存忙时卡住主线程；代理没有实现可选方法、URL 无效时崩溃；空的批量或链式请求不回调；链式请求结束后不能再次使用；每次带事件 block 的 `start` 都留下一个 accessory；不同服务器的相同路径共用缓存；两个文件下载到同一目录时内容拼错；配置证书锁定时崩溃。
- **DNS**：没有域名的地址崩溃；映射互相指向时死循环；`https://host@ip:port` 端口被截断；晚到的旧映射覆盖新映射；传入的数组之后被修改时影响映射。
- **Protocol**：一些格式异常的 URL（例如没有主机名）会让 Release 包崩溃；delegate 没有实现可选的证书方法时崩溃；调试日志一直保存见过的线程；注销没有登记过的 scheme 时死锁；证书被拒绝后一直等待；证书回调调用两次；重定向带上旧的 Host。
- **Default**：请求进行中重置 session，回调丢失或弄混，其他线程同时发请求时崩溃；内容很小的上传有时收不到进度（Request 等用到上传进度的模块也已修复）；`constructingBodyWithBlock` 的内容没有发送；Host 残留到后续请求。
- **Download**：下载进行中重置 session，回调丢失或弄混；误删目录；写入失败当作成功；多线程下载崩溃。
- **RetryRequest**：优先级低于普通请求，设备忙时明显变慢；收不到上传进度；取消后泄漏或继续发送；key 重复导致请求互相取消。
- **Upload**：优先级过低，设备忙时可能晚几秒才开始；文件不存在时崩溃；空文件不回调；进度重复累加；所有分片同时读进内存；流式上传重发时内容错误；多线程读取 `MD5` 时的数据竞争，可能崩溃。
