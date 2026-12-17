//
//  HJTestRequest.m
//  HJNetwork
//

#import "HJTestRequest.h"

@implementation HJTestRequest

+ (instancetype)requestWithUrl:(NSString *)url {
    HJTestRequest *request = [self new];
    request.url = url;
    request.cacheTime = -1;
    return request;
}

- (NSString *)requestUrl { return self.url; }
- (id)requestArgument { return self.argument; }
- (HJRequestMethod)requestMethod { return self.method; }
- (HJRequestSerializerType)requestSerializerType { return self.bodyType; }
- (NSInteger)cacheTimeInSeconds { return self.cacheTime; }

@end

@implementation HJTestObserver

- (instancetype)init {
    self = [super init];
    if (self) _events = [NSMutableArray array];
    return self;
}

- (void)add:(NSString *)event {
    [_events addObject:event];
    if (_onEvent) _onEvent(event);
}

- (void)requestFinished:(HJCoreRequest *)request { [self add:@"finished"]; }
- (void)requestFailed:(HJCoreRequest *)request { [self add:@"failed"]; }
- (void)requestWillStart:(id)request { [self add:@"willStart"]; }
- (void)requestWillStop:(id)request { [self add:@"willStop"]; }
- (void)requestDidStop:(id)request { [self add:@"didStop"]; }
- (void)batchRequestFinished:(HJBatchRequest *)batchRequest { [self add:@"finished"]; }
- (void)batchRequestFailed:(HJBatchRequest *)batchRequest { [self add:@"failed"]; }
- (void)chainRequestFinished:(HJChainRequest *)chainRequest { [self add:@"finished"]; }
- (void)chainRequestFailed:(HJChainRequest *)chainRequest failedCoreRequest:(HJCoreRequest *)request { [self add:@"failed"]; }

@end

@implementation HJRequestTestCase

- (void)setUp {
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if ([request.path isEqualToString:@"/fail"]) return [HJTestServerResponse status:500 body:nil];
        if ([request.path isEqualToString:@"/text"]) {
            HJTestServerResponse *response = [HJTestServerResponse text:@"not json"];
            response.headers = @{ @"Content-Type": @"application/json" };
            return response;
        }
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"ok": @1 }];
        if ([request.path isEqualToString:@"/slow"]) response.delay = 0.5;
        return response;
    }];
    XCTAssertNotNil(_server);
}

- (void)tearDown {
    [_server stop];
    _server = nil;
}

- (HJTestRequest *)request:(NSString *)path {
    return [HJTestRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:path]];
}

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!condition()) {
        if (limit.timeIntervalSinceNow < 0) return NO;
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
    return YES;
}

- (void)waitFor:(NSTimeInterval)seconds {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    [self waitUntil:^{ return (BOOL)(end.timeIntervalSinceNow < 0); }];
}

@end
