//
//  ViewController.m
//  HJNetworkDemo
//
//  Created by navy on 2020/12/23.
//

#import "ViewController.h"
#import <HJTask/HJTask.h>
#import "DMCommonRequest.h"
#import "DMDemoServer.h"
#import "DMDNSTest.h"
#import "DMDownloadRequest.h"
#import "DMHTTPRequest.h"
#import "DMHTTPSessionManager.h"
#import "DMNetworkAgent.h"
#import "DMExtensionWork.h"
#import "DMUploadRequest.h"
#import "HJUploadCustomConfig.h"
#import "HJNetworkDemo-Swift.h"
#import "HJUploadRequest.h"
#import "ImageViewController.h"
#import "WKWebViewController.h"

/// One button for each example. The results are in the log below, and the requests go to DMDemoServer.
@implementation ViewController {
    UITextView *_log;
    HJTaskManager *_taskManager;
    DMDownloadRequest *_download;
    HJUploadKey _uploadKey;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"HJNetwork 示例";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _taskManager = [HJTaskManager new];
    _taskManager.qualityOfService = NSQualityOfServiceUserInitiated;  // the user waits for the result
    
    UIStackView *buttons = [self stackWithViews:@[
        [self rowWithButtons:@[[self buttonWithTitle:@"GET" action:@selector(sendGet)],
                               [self buttonWithTitle:@"POST" action:@selector(sendPost)],
                               [self buttonWithTitle:@"404" action:@selector(sendMissing)],
                               [self buttonWithTitle:@"Session" action:@selector(sendWithSessionManager)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"重试" action:@selector(retry)],
                               [self buttonWithTitle:@"重试下载" action:@selector(retryDownload)],
                               [self buttonWithTitle:@"任务上传" action:@selector(uploadAsTask)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"分片上传" action:@selector(upload)],
                               [self buttonWithTitle:@"加密上传" action:@selector(uploadEncrypted)],
                               [self buttonWithTitle:@"取消上传" action:@selector(cancelUpload)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"下载" action:@selector(download)],
                               [self buttonWithTitle:@"暂停下载" action:@selector(pauseDownload)],
                               [self buttonWithTitle:@"清空" action:@selector(clear)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"解析域名" action:@selector(resolveURL)],
                               [self buttonWithTitle:@"标记不可用" action:@selector(reportNegative)],
                               [self buttonWithTitle:@"标记可用" action:@selector(reportPositive)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"图片" action:@selector(showImages)],
                               [self buttonWithTitle:@"网页" action:@selector(showWebView)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"自定义扩展" action:@selector(runExtension:)],
                               [self buttonWithTitle:@"操作扩展" action:@selector(runExtension:)]]],
        [self rowWithButtons:@[[self buttonWithTitle:@"小组件" action:@selector(runExtension:)],
                               [self buttonWithTitle:@"通知扩展" action:@selector(runExtension:)]]],
    ]];
    
    _log = [UITextView new];
    _log.editable = NO;
    _log.accessibilityIdentifier = @"log";
    _log.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _log.backgroundColor = UIColor.secondarySystemBackgroundColor;
    
    UIStackView *stack = [self stackWithViews:@[buttons, _log]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:8],
        [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-12],
        [stack.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
    ]];
}

#pragma mark - Views

- (UIStackView *)stackWithViews:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    return stack;
}

- (UIStackView *)rowWithButtons:(NSArray<UIButton *> *)buttons {
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:buttons];
    row.distribution = UIStackViewDistributionFillEqually;
    row.spacing = 8;
    return row;
}

- (UIButton *)buttonWithTitle:(NSString *)title action:(SEL)action {
    UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
    configuration.title = title;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(8, 2, 8, 2);
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

/// On the main thread
- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    _log.text = [_log.text stringByAppendingFormat:@"%@\n", line];
    [_log scrollRangeToVisible:NSMakeRange(_log.text.length, 0)];
}

- (void)clear {
    _log.text = @"";
}

#pragma mark - Requests

- (void)sendGet {
    [self send:[[DMHTTPRequest alloc] initWithRequestUrl:@"get"] name:@"GET"];
}

- (void)sendPost {
    [self send:[[DMCommonRequest alloc] initWithUrl:@"post"
                                    requestArgument:@{ @"name": @"HJNetwork" }
                                        headerField:@{ @"X-Demo": @"1" }
                                      requestMethod:HJRequestMethodPOST
                              requestSerializerType:HJRequestSerializerTypeJSON
                             responseSerializerType:HJResponseSerializerTypeJSON] name:@"POST"];
}

- (void)sendMissing {
    [self send:[[DMHTTPRequest alloc] initWithRequestUrl:@"status/404"] name:@"404"];
}

- (void)send:(DMBaseRequest *)request name:(NSString *)name {
    [request startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest *request) {
        NSDictionary *answer = request.responseJSONObject;
        // appver is added by DMBaseUrlFilter
        NSString *sent = answer[@"json"] ? [NSString stringWithFormat:@"，name=%@，x-demo=%@", answer[@"json"][@"name"], answer[@"headers"][@"x-demo"]] : @"";
        [self log:@"%@ 成功：appver=%@%@", name, answer[@"args"][@"appver"], sent];
    } failure:^(__kindof HJCoreRequest *request) {
        [self log:@"%@ 失败：状态码 %ld，错误码 %ld", name, (long)request.responseStatusCode, (long)request.error.code];
    }];
}

/// HJHTTPSessionManager, without a request class
- (void)sendWithSessionManager {
    [[DMHTTPSessionManager manager] GET:[DMDemoServer urlWithPath:@"get"] parameters:@{ @"key": @"value" } headers:nil progress:nil success:^(NSURLSessionDataTask *task, id responseObject) {
        [self log:@"Session 成功：key=%@", responseObject[@"args"][@"key"]];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        [self log:@"Session 失败：%@", error.localizedDescription];
    }];
}

#pragma mark - Retry

/// The first 2 answers are 503
- (void)retry {
    HJRetryRequestConfig *config = [HJRetryRequestConfig defaultConfig];
    config.retryInterval = 1;
    NSString *path = [@"flaky/2?id=" stringByAppendingString:NSUUID.UUID.UUIDString];
    __block NSInteger attempts = 0;
    [HJRetryRequestManager requestWithConfig:config retryRequest:^HJCoreRequest *{
        attempts++;     // one attempt at a time
        return [[DMHTTPRequest alloc] initWithRequestUrl:path];
    } requestProgress:nil requestCompletion:^(HJRetryRequestStatus status, id callbackInfo, NSError *error) {
        [self log:@"重试%@：第 %ld 次", status == HJRetryRequestStatusSuccess ? @"成功" : @"失败", (long)attempts];
    }];
}

- (void)retryDownload {
    NSString *folder = [DMDownloadRequest saveBasePath];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    HJRetryRequestConfig *config = [HJRetryRequestConfig defaultConfig];
    [HJRetryRequestManager requestWithConfig:config retryRequest:^HJCoreRequest *{
        DMDownloadRequest *request = [[DMDownloadRequest alloc] initWithTimeout:20 requestUrl:@"image"];
        request.ignoreResumableData = YES;
        return request;
    } requestProgress:nil requestCompletion:^(HJRetryRequestStatus status, id callbackInfo, NSError *error) {
        NSString *path = [folder stringByAppendingPathComponent:@"image"];
        UIImage *image = error ? nil : [UIImage imageWithContentsOfFile:path];
        [self log:@"重试下载%@：图片宽 %.0f", image ? @"成功" : @"失败", image.size.width];
    }];
}

#pragma mark - Upload

/// A request that is also a task
- (void)uploadAsTask {
    NSString *path = [NSBundle.mainBundle pathForResource:@"head" ofType:@"jpeg"];
    DMUploadRequest *request = [[DMUploadRequest alloc] initWithPath:path];
    [_taskManager runTask:request progress:nil completion:^(HJTaskKey key, HJTaskStage stage, id callbackInfo, NSError *error) {
        [self log:@"任务上传%@：服务器收到 %@ 字节", error ? @"失败" : @"成功", callbackInfo[@"length"]];
    }];
}

- (void)upload {
    [self uploadWithConfig:[HJUploadCustomConfig defaultConfig] name:@"分片上传"];
}

- (void)uploadEncrypted {
    HJUploadCustomConfig *config = [HJUploadCustomConfig defaultConfig];
    config.cryptoEnable = YES;
    [self uploadWithConfig:config name:@"加密上传"];
}

- (void)uploadWithConfig:(HJUploadConfig *)config name:(NSString *)name {
    NSString *path = [NSBundle.mainBundle pathForResource:@"gamker" ofType:@"mp4"];
    __block double progressed = 0;
    _uploadKey = [HJUploadManager uploadWithFilePath:path url:nil config:config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        return [[HJUploadRequest alloc] initWithFragment:fragment];
    } uploadProgress:^(NSProgress *progress) {
        progressed = progress.fractionCompleted;
    } uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id callbackInfo, NSError *error) {
        if (status == HJUploadStatusCancel) {
            [self log:@"%@已取消", name];
        } else {
            [self log:@"%@%@：%lu 片，进度 %.0f%%", name, error ? @"失败" : @"成功", (unsigned long)[callbackInfo count], progressed * 100];
        }
    }];
}

- (void)cancelUpload {
    [HJUploadManager cancelUpload:_uploadKey];
}

#pragma mark - Download

/// Takes 4 seconds. A download that was paused goes on where it was.
- (void)download {
    if (_download) return;
    [NSFileManager.defaultManager createDirectoryAtPath:[DMDownloadRequest saveBasePath] withIntermediateDirectories:YES attributes:nil error:NULL];
    DMDownloadRequest *request = [[DMDownloadRequest alloc] initWithTimeout:20 requestUrl:@"file/2000000?seconds=4"];
    __block int64_t start = -1;
    request.resumableDownloadProgressBlock = ^(NSProgress *progress) {
        if (start < 0) start = progress.completedUnitCount;
    };
    _download = request;
    [self log:@"下载开始"];
    [request startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest *request) {
        self->_download = nil;
        NSString *path = [[DMDownloadRequest saveBasePath] stringByAppendingPathComponent:@"2000000"];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
        [self log:@"下载成功：文件 %llu 字节，%@", attributes.fileSize, start > 500000 ? @"从断点继续" : @"从头开始"];
    } failure:^(__kindof HJCoreRequest *request) {
        self->_download = nil;
        [self log:@"下载停止：错误码 %ld", (long)request.error.code];
    }];
}

- (void)pauseDownload {
    [_download stop];
}

#pragma mark - DNS

- (void)resolveURL {
    [self log:@"解析：%@", [DMDNSTest resolveURL]];
}

- (void)reportNegative {
    [self log:@"标记不可用：%@", [DMDNSTest negative]];
}

- (void)reportPositive {
    [self log:@"标记可用：%@", [DMDNSTest positive]];
}

#pragma mark - Extension

/// The app and its extensions use one cache at the same time. The extensions also retry a request and upload a file.
- (void)runExtension:(UIButton *)sender {
    NSString *name = sender.configuration.title;
    [DMExtensionWork prepareWithServer:DMDemoServer.baseUrl completion:^(DMExtensionWork *work) {
        if (!work) {
            [self log:@"请求失败，或没有 App Group 的访问权限"];
            return;
        }
        [DMExtensionLauncher start:name from:self completionHandler:^(NSString *missing) {
            if (missing) {
                [self log:@"%@", missing];
                return;
            }
            [self log:@"等待%@", name];
            [work waitForExtension:name seconds:60 completion:^(NSArray<NSString *> *lines) {
                for (NSString *line in lines) [self log:@"%@", line];
            }];
        }];
    }];
}

#pragma mark - Pages

- (void)showImages {
    [self.navigationController pushViewController:[ImageViewController new] animated:YES];
}

- (void)showWebView {
    [self.navigationController pushViewController:[WKWebViewController new] animated:YES];
}

@end
