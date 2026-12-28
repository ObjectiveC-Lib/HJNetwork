//
//  HJHTTPSessionManagerTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJHTTPDefault.h>
#import <HJNetwork/HJDNSResolveManager.h>
#import <HJNetwork/HJProtocol.h>
#import "HJTestServer.h"
#import "HJTestURLCache.h"
#import "HJTestConcurrency.h"

@interface HJTestSessionManager : HJHTTPSessionManager
@property (nonatomic, assign) NSInteger setups;
@end

@implementation HJTestSessionManager
- (void)setupDefaultConfig {
    [super setupDefaultConfig];
    self.setups++;
    self.requestSerializer.timeoutInterval = 7;
}
@end

@interface HJTestDefaultProtocol : HJURLProtocol
@end
@implementation HJTestDefaultProtocol
@end

@interface HJHTTPSessionManagerTests : XCTestCase
@end

@implementation HJHTTPSessionManagerTests {
    HJTestServer *_server;
    HJNetworkConfig *_config;
    HJHTTPSessionManager *_manager;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"path": request.path }];
    }];
    _config = [HJNetworkConfig config];
    _config.baseUrl = _server.baseUrl;
    _manager = [HJHTTPSessionManager manager:_config];
}

- (void)tearDown {
    [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Runs `start` with a success and a failure block; returns the answer or the error
- (id)wait:(void (^)(void (^success)(NSURLSessionDataTask *, id), void (^failure)(NSURLSessionDataTask *, NSError *)))start {
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    __block id result = nil;
    start(^(NSURLSessionDataTask *task, id answer) {
        result = answer;
        [done fulfill];
    }, ^(NSURLSessionDataTask *task, NSError *error) {
        result = error;
        [done fulfill];
    });
    [self waitForExpectations:@[done] timeout:30];
    return result;
}

- (id)get:(NSString *)url with:(AFHTTPSessionManager *)manager headers:(NSDictionary *)headers {
    return [self wait:^(id success, id failure) {
        [manager GET:url parameters:nil headers:headers progress:nil success:success failure:failure];
    }];
}

/// Maps a.test to the server; everything else stays as it is and has no node
- (void)mapHost:(NSMutableArray *)asked {
    NSString *base = _server.baseUrl;
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        @synchronized (asked) {
            [asked addObject:url];
        }
        if (![url hasPrefix:@"http://a.test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
}

- (NSString *)bodyOf:(HJTestServerRequest *)request {
    return [[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding];
}

#pragma mark - Requests

- (void)testAllMethods {
    XCTAssertEqualObjects([self get:@"/get" with:_manager headers:nil], @{ @"path": @"/get" });
    [self wait:^(id success, id failure) { [self->_manager POST:@"/post" parameters:@{ @"a": @"1" } headers:nil progress:nil success:success failure:failure]; }];
    XCTAssertEqualObjects([self bodyOf:_server.requests.lastObject], @"a=1");
    [self wait:^(id success, id failure) { [self->_manager PUT:@"/put" parameters:nil headers:nil success:success failure:failure]; }];
    [self wait:^(id success, id failure) { [self->_manager PATCH:@"/patch" parameters:nil headers:nil success:success failure:failure]; }];
    [self wait:^(id success, id failure) { [self->_manager DELETE:@"/delete" parameters:nil headers:nil success:success failure:failure]; }];
    XCTAssertEqualObjects([_server.requests valueForKey:@"method"], (@[@"GET", @"POST", @"PUT", @"PATCH", @"DELETE"]));
}

- (void)testMultipartForm {
    // Big enough for several pieces, for small ones see testProgressOfSmallBodies
    NSMutableData *file = [[@"content of the file" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [file appendData:[[@"" stringByPaddingToLength:HJTestLength(1 << 20, 50000) withString:@"x" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding]];
    for (NSNumber *dns in @[@NO, @YES]) {
        if (dns.boolValue) [self mapHost:[NSMutableArray array]];
        NSString *url = dns.boolValue ? @"http://a.test/form" : @"/form";
        __block int64_t sent = 0;
        id answer = [self wait:^(id success, id failure) {
            [self->_manager POST:url parameters:@{ @"name": @"value" } headers:@{ @"X-Own": @"1" } constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
                [form appendPartWithFileData:file name:@"file" fileName:@"a.txt" mimeType:@"text/plain"];
            } progress:^(NSProgress *progress) {
                @synchronized (self) { sent = progress.completedUnitCount; }
            } success:success failure:failure];
        }];
        XCTAssertEqualObjects(answer, @{ @"path": @"/form" });
        HJTestServerRequest *request = _server.requests.lastObject;
        XCTAssertTrue([request.headers[@"content-type"] hasPrefix:@"multipart/form-data"], @"%@", request.headers);
        XCTAssertTrue([[self bodyOf:request] containsString:@"content of the file"]);
        XCTAssertTrue([[self bodyOf:request] containsString:@"value"]);
        XCTAssertEqualObjects(request.headers[@"x-own"], @"1");
        if (dns.boolValue) XCTAssertEqualObjects(request.headers[@"host"], @"a.test");
        // the progress comes on another thread, it may be later than the answer
        NSPredicate *hasProgress = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            @synchronized (self) { return sent > 0; }
        }];
        [self waitForExpectations:@[[self expectationForPredicate:hasProgress evaluatedWithObject:self handler:nil]] timeout:30];
    }
}

#pragma mark - DNS

- (void)testHostHeaderBelongsToOneRequest {
    [self mapHost:[NSMutableArray array]];
    XCTAssertEqualObjects([self get:@"http://a.test/x" with:_manager headers:nil], @{ @"path": @"/x" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test");
    
    [self get:[_server.baseUrl stringByAppendingString:@"/y"] with:_manager headers:nil];
    XCTAssertTrue([_server.requests.lastObject.headers[@"host"] hasPrefix:@"127.0.0.1"], @"%@", _server.requests.lastObject.headers[@"host"]);
    XCTAssertNil([_manager.requestSerializer valueForHTTPHeaderField:@"host"]);
    
    // headers of the caller are kept, and win
    [self get:@"http://a.test/x" with:_manager headers:@{ @"X-Own": @"1", @"Host": @"own.test" }];
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-own"], @"1");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"own.test");
}

- (void)testDNSWithBaseUrl {
    NSMutableArray *asked = [NSMutableArray array];
    [self mapHost:asked];
    _config.baseUrl = @"http://a.test/v1";
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
    XCTAssertEqualObjects([self get:@"users?id=1" with:manager headers:nil], @{ @"path": @"/v1/users" });
    XCTAssertEqualObjects(asked, @[@"http://a.test/v1/users?id=1"]);
    XCTAssertEqualObjects(_server.requests.lastObject.query, @"id=1");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test");
    
    _config.useDNS = NO;
    [self get:_server.baseUrl with:manager headers:nil];
    XCTAssertEqual(asked.count, 1);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// An unusable address must not stop the request
- (void)testBadNode {
    _config.useDNS = YES;
    for (NSString *url in @[@"", @"http://[", @"127.0.0.1", @"not a url", @"http://bad host/x", @"ftp://127.0.0.1/z", @"http:///z"]) {
        _config.dnsNodeBlock = ^HJDNSNode *(NSString *original) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = url;
            node.host = @"a.test";
            return node;
        };
        XCTAssertEqualObjects([self get:@"/z" with:_manager headers:nil], @{ @"path": @"/z" }, @"%@", url);
        XCTAssertNotEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test", @"%@", url);
    }
    _config.dnsNodeBlock = nil;
    XCTAssertEqualObjects([self get:@"/z" with:_manager headers:nil], @{ @"path": @"/z" });
}

/// Before: b.test got what the URL cache had for a.test, as both have the same node
- (void)testURLCacheKeepsDomainsApart {
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = HJTestCachingConfiguration();
        config.useDNS = YES;
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
        manager.requestSerializer.HTTPShouldHandleCookies = cookies.boolValue;
        NSArray *problems = HJTestURLCacheProblems(config.sessionConfiguration.URLCache, YES, ^(NSString *baseUrl) {
            config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
                NSURLComponents *components = [NSURLComponents componentsWithString:url];
                if (![components.host hasSuffix:@".test"]) return nil;
                HJDNSNode *node = [HJDNSNode new];
                node.host = components.host;
                node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
                return node;
            };
        }, ^(NSString *url) {
            id answer = [self get:url with:manager headers:nil];
            return [answer isKindOfClass:NSDictionary.class] ? answer : @{ @"error": [answer description] ?: @"" };
        });
        XCTAssertEqualObjects(problems, @[]);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

- (HJHTTPSessionManager *)cachingManagerWithConfig:(HJNetworkConfig *)config {
    config.sessionConfiguration = HJTestCachingConfiguration();
    config.useDNS = YES;
    [self useNode:_server.baseUrl with:config];
    return [HJHTTPSessionManager manager:config];
}

- (void)useNode:(NSString *)baseUrl with:(HJNetworkConfig *)config {
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURLComponents *components = [NSURLComponents componentsWithString:url];
        if (![components.host hasSuffix:@".test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.host = components.port ? [NSString stringWithFormat:@"%@:%@", components.host, components.port] : components.host;
        node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
        return node;
    };
}

- (NSDictionary *)load:(NSString *)url parameters:(NSDictionary *)parameters policy:(NSURLRequestCachePolicy)policy
               headers:(NSDictionary *)headers with:(HJHTTPSessionManager *)manager {
    manager.requestSerializer.cachePolicy = policy;
    id answer = [self wait:^(id success, id failure) {
        [manager GET:url parameters:parameters headers:headers progress:nil success:success failure:failure];
    }];
    return [answer isKindOfClass:NSError.class] ? @{ @"code": @([answer code]) } : answer;
}

/// Before: the answers of a node were not stored, so nothing was found
- (void)testURLCacheOfTheDomain {
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
        manager.requestSerializer.HTTPShouldHandleCookies = cookies.boolValue;
        NSArray *problems = HJTestURLCacheOfDomainProblems(^(NSString *baseUrl) {
            [self useNode:baseUrl with:config];
        }, ^(NSString *url, NSURLRequestCachePolicy policy, NSDictionary *headers) {
            return [self load:url parameters:nil policy:policy headers:headers with:manager];
        });
        XCTAssertEqualObjects(problems, @[]);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// Before: b.test got the answer of a.test, as http://a.test@ip/path and http://b.test@ip/path are sent to the same URL
- (void)testURLCacheOfTheHostInTheURL {
    HJDNSResolveManager *resolver = [HJDNSResolveManager manager];
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
        manager.requestSerializer.HTTPShouldHandleCookies = cookies.boolValue;
        config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            return [resolver resolveURL:[NSURL URLWithString:url]];
        };
        NSArray *problems = HJTestURLCacheOfHostInURLProblems(config.sessionConfiguration.URLCache, nil, ^(NSString *url, NSURLRequestCachePolicy policy, NSDictionary *headers) {
            return [self load:url parameters:nil policy:policy headers:headers with:manager];
        });
        XCTAssertEqualObjects(problems, @[]);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// Before: only the user name in http://a.test@ip/path is a domain, but the answers for any other user name were not stored either
- (void)testURLCacheOfAUserNameThatIsNotADomain {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"host": request.headers[@"host"] ?: @"" }];
        response.headers = @{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600" };
        return response;
    }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
    NSString *baseUrl = server.baseUrl;
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [baseUrl stringByAppendingString:[NSURL URLWithString:url].path];
        node.host = @"alias.test";
        return node;
    };
    NSDictionary *(^load)(NSString *, NSURLRequestCachePolicy) = ^(NSString *url, NSURLRequestCachePolicy policy) {
        return [self load:url parameters:nil policy:policy headers:nil with:manager];
    };
    NSDictionary *answer = @{ @"host": @"alias.test" }, *nothing = @{ @"code": @(NSURLErrorResourceUnavailable) };
    for (NSString *user in @[@"user", @"alias.test"]) {
        NSString *url = [NSString stringWithFormat:@"http://%@@cname.test:9/x", user];
        XCTAssertEqualObjects(load(url, NSURLRequestUseProtocolCachePolicy), answer);
        XCTAssertEqualObjects(load(url, NSURLRequestReturnCacheDataDontLoad), [user isEqual:@"user"] ? answer : nothing, @"%@", user);
    }
    XCTAssertEqual(server.requests.count, 2);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    [server stop];
}

/// The 304 is the answer to a question of the app, so it gets that one, as without a node
- (void)testAppGetsTheAnswerToItsCondition {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        BOOL isKnown = request.headers[@"if-none-match"] != nil;
        HJTestServerResponse *response = isKnown ? [HJTestServerResponse status:304 body:nil] : [HJTestServerResponse JSON:@{ @"content": @1 }];
        response.headers = @{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600", @"ETag": isKnown ? @"\"2\"" : @"\"1\"" };
        return response;
    }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
    [self useNode:server.baseUrl with:config];
    AFHTTPResponseSerializer *serializer = [AFHTTPResponseSerializer serializer];
    serializer.acceptableStatusCodes = [NSIndexSet indexSetWithIndex:304];
    [self load:@"http://a.test:9/x" parameters:nil policy:NSURLRequestUseProtocolCachePolicy headers:nil with:manager];
    AFHTTPResponseSerializer *old = manager.responseSerializer;
    manager.responseSerializer = serializer;
    __block NSHTTPURLResponse *response = nil;
    __block NSInteger asked = 0;
    [manager setDataTaskWillCacheResponseBlock:^NSCachedURLResponse *(NSURLSession *session, NSURLSessionDataTask *task, NSCachedURLResponse *proposed) {
        asked++;
        return proposed;
    }];
    XCTestExpectation *done = [self expectationWithDescription:@"304"];
    [manager GET:@"http://a.test:9/x" parameters:nil headers:@{ @"If-None-Match": @"\"1\"" } progress:nil success:^(NSURLSessionDataTask *task, NSData *data) {
        response = (NSHTTPURLResponse *)task.response;
        XCTAssertEqual(data.length, 0);
        [done fulfill];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        XCTFail(@"%@", error);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:10];
    XCTAssertEqual(response.statusCode, 304);
    XCTAssertEqualObjects([response valueForHTTPHeaderField:@"ETag"], @"\"2\"");
    XCTAssertEqual(asked, 1);
    manager.responseSerializer = old;
    XCTAssertEqualObjects([self load:@"http://a.test:9/x" parameters:nil policy:NSURLRequestReturnCacheDataDontLoad headers:nil with:manager], @{ @"content": @1 });
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    [server stop];
}

/// The parameters belong to the original URL too, also if the node has another path. A redirect there can't be mapped back.
- (void)testURLCacheOfTheDomainWithParametersAndPath {
    NSArray *paths = @[@"/x", @"/x?a=1"];
    for (NSString *path in paths) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
        NSString *address = [_server.baseUrl stringByAppendingString:@"/other/path?node=1"];
        config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = address;
            return node;
        };
        [manager setDataTaskWillCacheResponseBlock:^NSCachedURLResponse *(NSURLSession *session, NSURLSessionDataTask *task, NSCachedURLResponse *response) {
            return response;
        }];
        NSString *url = [@"http://a.test:9" stringByAppendingString:path];
        NSDictionary *sent = [self load:url parameters:@{ @"p": @"1" } policy:NSURLRequestUseProtocolCachePolicy headers:nil with:manager];
        XCTAssertEqualObjects(sent, @{ @"path": @"/other/path" });
        XCTAssertEqualObjects([self load:url parameters:@{ @"p": @"1" } policy:NSURLRequestReturnCacheDataDontLoad headers:nil with:manager], sent, @"%@", path);
        for (NSDictionary *other in @[@{ @"p": @"2" }, @{}]) {
            XCTAssertEqualObjects([self load:url parameters:other policy:NSURLRequestReturnCacheDataDontLoad headers:nil with:manager],
                                  @{ @"code": @(NSURLErrorResourceUnavailable) }, @"%@ %@", path, other);
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// The app decides first, as without a node
- (void)testAppDecidesWhatIsStored {
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
    NSDictionary *(^load)(NSString *, NSURLRequestCachePolicy) = ^(NSString *path, NSURLRequestCachePolicy policy) {
        return [self load:[@"http://a.test:9" stringByAppendingString:path] parameters:nil policy:policy headers:nil with:manager];
    };
    NSDictionary *nothing = @{ @"code": @(NSURLErrorResourceUnavailable) };
    __block NSInteger asked = 0;
    [manager setDataTaskWillCacheResponseBlock:^NSCachedURLResponse *(NSURLSession *session, NSURLSessionDataTask *task, NSCachedURLResponse *response) {
        asked++;
        NSString *path = task.currentRequest.URL.path;
        if ([path isEqualToString:@"/refused"]) return nil;
        BOOL isForbidden = [path isEqualToString:@"/forbidden"];
        return [[NSCachedURLResponse alloc] initWithResponse:response.response data:[@"{\"changed\":1}" dataUsingEncoding:NSUTF8StringEncoding]
                                                    userInfo:@{ @"mine": @1 }
                                               storagePolicy:isForbidden ? NSURLCacheStorageNotAllowed : NSURLCacheStorageAllowedInMemoryOnly];
    }];
    for (NSString *path in @[@"/refused", @"/forbidden"]) {
        XCTAssertEqualObjects(load(path, NSURLRequestUseProtocolCachePolicy), @{ @"path": path });
        XCTAssertEqualObjects(load(path, NSURLRequestReturnCacheDataDontLoad), nothing);
    }
    XCTAssertEqual(asked, 2);
    XCTAssertEqualObjects(load(@"/changed", NSURLRequestUseProtocolCachePolicy), @{ @"path": @"/changed" });
    XCTAssertEqualObjects(load(@"/changed", NSURLRequestReturnCacheDataDontLoad), @{ @"changed": @1 });
    NSURLRequest *own = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test:9/changed"]];
    NSCachedURLResponse *stored = [config.sessionConfiguration.URLCache cachedResponseForRequest:own];
    XCTAssertEqualObjects(stored.userInfo, @{ @"mine": @1 });
    XCTAssertEqual(stored.storagePolicy, NSURLCacheStorageAllowedInMemoryOnly);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// The system does not use the answers of HEAD requests. What is stored for them would replace that of GET.
- (void)testAnswerOfHEADIsNotStored {
    HJHTTPSessionManager *manager = [self cachingManagerWithConfig:[HJNetworkConfig config]];
    NSString *url = @"http://a.test:9/x";
    NSDictionary *sent = [self load:url parameters:nil policy:NSURLRequestUseProtocolCachePolicy headers:nil with:manager];
    XCTestExpectation *done = [self expectationWithDescription:@"HEAD"];
    [manager HEAD:url parameters:nil headers:nil success:^(NSURLSessionDataTask *task) { [done fulfill]; } failure:nil];
    [self waitForExpectations:@[done] timeout:10];
    XCTAssertEqualObjects(sent, @{ @"path": @"/x" });
    XCTAssertEqualObjects([self load:url parameters:nil policy:NSURLRequestReturnCacheDataDontLoad headers:nil with:manager], sent);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Nothing tells which domain a request belongs to that the app has made or changed itself
- (void)testRequestOfTheAppForARedirectIsNotStored {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"host": request.headers[@"host"] ?: @"" }];
        response.headers = @{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600", @"Location": @"/end" };
        if ([request.path isEqualToString:@"/start"]) response.statusCode = 302;
        return response;
    }];
    for (NSString *kind in @[@"new", @"host", @"path", @"same"]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
        [self useNode:server.baseUrl with:config];
        [manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
            NSMutableURLRequest *changed = [kind isEqualToString:@"new"] ? [NSMutableURLRequest requestWithURL:request.URL] : [request mutableCopy];
            if (![kind isEqualToString:@"path"] && ![kind isEqualToString:@"same"]) [changed setValue:@"b.test" forHTTPHeaderField:@"Host"];
            if ([kind isEqualToString:@"path"]) changed.URL = [NSURL URLWithString:@"/other" relativeToURL:request.URL].absoluteURL;
            [changed setValue:@"1" forHTTPHeaderField:@"X-Mine"];
            return changed;
        }];
        NSDictionary *answer = [self load:@"http://a.test:9/start" parameters:nil policy:NSURLRequestUseProtocolCachePolicy headers:nil with:manager];
        XCTAssertNotNil(answer[@"host"], @"%@ %@", kind, answer);
        [NSThread sleepForTimeInterval:0.3];
        for (NSString *base in @[@"http://a.test:9", @"http://b.test", server.baseUrl]) {
            for (NSString *path in @[@"/start", @"/end", @"/other"]) {
                NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
                BOOL isStored = [config.sessionConfiguration.URLCache cachedResponseForRequest:request] != nil;
                BOOL isRight = [kind isEqualToString:@"same"] && [request.URL.absoluteString isEqualToString:@"http://a.test:9/end"];
                XCTAssertEqual(isStored, isRight, @"%@ %@%@", kind, base, path);
            }
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
    [server stop];
}

/// Before: b.test got the answer for a.test when the app returned a new request in its block for redirects
- (void)testNewRequestOfTheAppForARedirectKeepsDomainsApart {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"host": request.headers[@"host"] ?: @"" }];
        response.headers = @{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600", @"Location": @"/me" };
        if ([request.path isEqualToString:@"/move"]) response.statusCode = 302;
        return response;
    }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJHTTPSessionManager *manager = [self cachingManagerWithConfig:config];
    [self useNode:server.baseUrl with:config];
    [manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        NSMutableURLRequest *new = [NSMutableURLRequest requestWithURL:request.URL];
        new.allHTTPHeaderFields = request.allHTTPHeaderFields;
        return new;
    }];
    for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
        NSDictionary *answer = [self load:[NSString stringWithFormat:@"http://%@/move", host] parameters:nil
                                   policy:NSURLRequestUseProtocolCachePolicy headers:nil with:manager];
        XCTAssertEqualObjects(answer, @{ @"host": host });
        [NSThread sleepForTimeInterval:0.3];
    }
    XCTAssertEqual(server.requests.count, 6);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    [server stop];
}

/// Nothing is sent, so only what is stored for the domain itself may be found
- (void)testOnlyTheURLCacheOfTheDomainWithoutLoading {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = HJTestCachingConfiguration();
    config.useDNS = YES;
    NSString *baseUrl = _server.baseUrl;
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURLComponents *components = [NSURLComponents componentsWithString:url];
        if (![components.host hasSuffix:@".test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.host = components.host;
        node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
        return node;
    };
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
    manager.requestSerializer.cachePolicy = NSURLRequestReturnCacheDataDontLoad;
    for (NSString *base in @[baseUrl, @"http://a.test"]) {
        NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:@"/x"]]];
        NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                           headerFields:@{ @"Content-Type": @"application/json" }];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"from": base } options:0 error:nil];
        [config.sessionConfiguration.URLCache storeCachedResponse:[[NSCachedURLResponse alloc] initWithResponse:response data:data] forRequest:request];
        id answer = [self get:@"http://a.test/x" with:manager headers:nil];
        if (base == baseUrl) XCTAssertEqual([answer isKindOfClass:NSError.class] ? [answer code] : 0, NSURLErrorResourceUnavailable, @"%@", answer);
        else XCTAssertEqualObjects(answer, @{ @"from": base });
    }
    XCTAssertEqual(_server.requests.count, 0);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

- (void)testConcurrentHosts {
    [self mapHost:[NSMutableArray array]];
    NSString *direct = _server.baseUrl;
    HJHTTPSessionManager *manager = _manager;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(60, ^(size_t i) {
        dispatch_group_enter(group);
        [manager GET:[i % 2 ? @"http://a.test" : direct stringByAppendingFormat:@"/%zu", i % 2] parameters:nil headers:nil progress:nil
             success:^(NSURLSessionDataTask *task, id answer) { dispatch_group_leave(group); }
             failure:^(NSURLSessionDataTask *task, NSError *error) {
            XCTFail(@"%@", error);
            dispatch_group_leave(group);
        }];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"all"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqual(_server.requests.count, 60);
    for (HJTestServerRequest *request in _server.requests) {
        XCTAssertEqual([request.headers[@"host"] isEqualToString:@"a.test"], [request.path isEqualToString:@"/1"], @"%@", request.headers);
    }
}

#pragma mark - Certificates

- (void)testConfigRulesApply {
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"safe": @1 }];
    }];
    _config.baseUrl = safe.baseUrl;
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
    XCTAssertTrue([[self get:@"/" with:manager headers:nil] isKindOfClass:NSError.class]);
    _config.trustedCertificateFingerprints = @[HJTestServer.certificateFingerprint];
    XCTAssertEqualObjects([self get:@"/" with:manager headers:nil], @{ @"safe": @1 });
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Before: an exception for an invalid value, and no end before the timeout when the block was dropped
- (void)testHandlerAnswers {
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"safe": @1 }];
    }];
    typedef void (^HJTestAnswer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *);
    id (^run)(id (^)(NSURLAuthenticationChallenge *, HJTestAnswer)) = ^id(id (^answer)(NSURLAuthenticationChallenge *, HJTestAnswer)) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.baseUrl = safe.baseUrl;
        config.sessionConfiguration.timeoutIntervalForRequest = 8;
        config.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
            return answer(challenge, completion);
        };
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
        manager.requestSerializer.timeoutInterval = 8;
        NSDate *start = [NSDate date];
        id result = [self get:@"/" with:manager headers:nil];
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4, @"%@", result);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
        return result;
    };
    NSDictionary *safeAnswer = @{ @"safe": @1 };
    // accepted: returned, called, called later, or both
    NSURLCredential *(^credential)(NSURLAuthenticationChallenge *) = ^(NSURLAuthenticationChallenge *challenge) {
        return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
    };
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return credential(challenge); }), safeAnswer);
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_global_queue(0, 0), ^{ completion(NSURLSessionAuthChallengeUseCredential, credential(challenge)); });
        return nil;
    }), safeAnswer);
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
        completion(NSURLSessionAuthChallengeUseCredential, credential(challenge));
        return credential(challenge);
    }), safeAnswer);
    // refused
    NSError *own = [NSError errorWithDomain:@"own" code:7 userInfo:nil];
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return own; }), own);
    for (id value in @[NSNull.null, @"yes", @42, @(NSURLSessionAuthChallengeUseCredential), @(NSURLSessionAuthChallengeCancelAuthenticationChallenge)]) {
        id result = run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return value == NSNull.null ? nil : value; });
        XCTAssertTrue([result isKindOfClass:NSError.class], @"%@", value);
    }
}

/// AFHTTPSessionManager throws if the base URL is not https, also when only absolute https URLs are used
- (void)testPinningWithoutASecureBaseUrl {
    AFSecurityPolicy *policy = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey withPinnedCertificates:[NSSet set]];
    _config.securityPolicy = policy;
    for (NSString *base in @[_server.baseUrl, @""]) {
        _config.baseUrl = base;
        HJHTTPSessionManager *manager = nil;
        XCTAssertNoThrow(manager = [HJHTTPSessionManager manager:self->_config]);
        XCTAssertEqual(manager.securityPolicy, policy, @"a handler can ask for the check with this policy");
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

#pragma mark - Creation

- (void)testWithoutConfig {
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:nil];
    XCTAssertNotNil(manager.securityPolicy, @"without a policy every certificate is refused");
    XCTAssertNil(manager.baseURL);
    XCTAssertEqualObjects([self get:[_server.baseUrl stringByAppendingString:@"/n"] with:manager headers:nil], @{ @"path": @"/n" });
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

- (void)testSubclassSetup {
    HJTestSessionManager *one = [HJTestSessionManager manager:_config];
    HJTestSessionManager *two = [HJTestSessionManager manager:nil];
    for (HJTestSessionManager *manager in @[one, two]) {
        XCTAssertEqualObjects(manager.class, HJTestSessionManager.class);
        XCTAssertEqual(manager.setups, 1);
        XCTAssertEqual(manager.requestSerializer.timeoutInterval, 7);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

- (void)testInstancesAreIndependent {
    HJHTTPSessionManager *other = [HJHTTPSessionManager manager:[HJNetworkConfig config]];
    XCTAssertNotEqual(other, _manager);
    [other.requestSerializer setValue:@"1" forHTTPHeaderField:@"X-Other"];
    [self get:@"/" with:_manager headers:nil];
    XCTAssertNil(_server.requests.lastObject.headers[@"x-other"]);
    [other invalidateSessionCancelingTasks:YES resetSession:NO];
}

- (void)testCopyKeepsTheConfig {
    [self mapHost:[NSMutableArray array]];
    [_manager.requestSerializer setValue:@"1" forHTTPHeaderField:@"X-Copied"];
    HJHTTPSessionManager *copy = [_manager copy];
    XCTAssertEqualObjects(copy.baseURL, _manager.baseURL);
    XCTAssertEqualObjects([self get:@"http://a.test/c" with:copy headers:nil], @{ @"path": @"/c" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-copied"], @"1");
    [copy invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Both modules together, without depending on each other
- (void)testRequestsThroughAProtocol {
    HJProtocolManager *shared = [HJProtocolManager sharedManager];
    shared.sessionConfiguration = [HJProtocolManager configurationWithProtocol:HJTestDefaultProtocol.class];
    shared.requestHeaderField = @{ @"X-Protocol": @"1" };
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = shared.sessionConfiguration;
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
    XCTAssertEqualObjects([self get:[_server.baseUrl stringByAppendingString:@"/p"] with:manager headers:nil], @{ @"path": @"/p" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-protocol"], @"1");
    // a form goes through the protocol as well
    [self wait:^(id success, id failure) {
        [manager POST:[self->_server.baseUrl stringByAppendingString:@"/f"] parameters:nil headers:nil constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
            [form appendPartWithFormData:[@"part" dataUsingEncoding:NSUTF8StringEncoding] name:@"n"];
        } progress:nil success:success failure:failure];
    }];
    XCTAssertTrue([[self bodyOf:_server.requests.lastObject] containsString:@"part"]);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    shared.requestHeaderField = nil;
    shared.sessionConfiguration = nil;
}

/// The system sometimes reports nothing for a small body that is sent at once. Run many times, it is rare.
- (void)testProgressOfSmallBodies {
    HJTestServer *refusing = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse status:413 body:nil];
    }];
    for (int i = 0; i < 600; i++) {
        _config.baseUrl = i % 2 ? refusing.baseUrl : _server.baseUrl;
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config]; // it happens with new connections
        __block int64_t sent = 0, total = 0, sentAtEnd = -1;
        __block BOOL isBackwards = NO;
        NSObject *lock = [NSObject new];
        XCTestExpectation *done = [self expectationWithDescription:@"done"];
        void (^end)(void) = ^{
            @synchronized (lock) { sentAtEnd = sent; }
            [done fulfill];
        };
        NSURLSessionDataTask *task = [manager POST:@"/form" parameters:nil headers:nil constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
            [form appendPartWithFormData:[@"abc" dataUsingEncoding:NSUTF8StringEncoding] name:@"name"];
        } progress:^(NSProgress *progress) {
            @synchronized (lock) {
                isBackwards = isBackwards || progress.completedUnitCount < sent;
                sent = progress.completedUnitCount;
                total = progress.totalUnitCount;
            }
        } success:^(NSURLSessionDataTask *t, id answer) { end(); } failure:^(NSURLSessionDataTask *t, NSError *error) { end(); }];
        [self waitForExpectations:@[done] timeout:30];
        int64_t length = [task.originalRequest valueForHTTPHeaderField:@"Content-Length"].longLongValue;
        XCTAssertGreaterThan(length, 0);
        @synchronized (lock) {
            XCTAssertEqual(sentAtEnd, length, @"number %d", i);
            XCTAssertEqual(total, length, @"number %d", i);
            XCTAssertFalse(isBackwards);
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// The new session counts its tasks from 1 again
- (void)testResetSession {
    HJTestServer *slow = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"slow": request.path }];
        response.delay = 0.4;
        return response;
    }];
    for (NSNumber *cancel in @[@YES, @NO]) {
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
        NSMutableDictionary *results = [NSMutableDictionary dictionary]; // on the main thread
        XCTestExpectation *done = [self expectationWithDescription:@"each request, once"];
        done.expectedFulfillmentCount = 6;
        void (^get)(NSString *, NSString *) = ^(NSString *name, NSString *url) {
            [manager GET:url parameters:nil headers:nil progress:nil success:^(NSURLSessionDataTask *task, id answer) {
                XCTAssertNil(results[name]);
                results[name] = answer;
                [done fulfill];
            } failure:^(NSURLSessionDataTask *task, NSError *error) {
                XCTAssertNil(results[name]);
                results[name] = @(error.code);
                [done fulfill];
            }];
        };
        for (int i = 0; i < 3; i++) get([NSString stringWithFormat:@"old%d", i], [slow.baseUrl stringByAppendingFormat:@"/%d", i]);
        [manager invalidateSessionCancelingTasks:cancel.boolValue resetSession:YES];
        for (int i = 0; i < 3; i++) get([NSString stringWithFormat:@"new%d", i], [NSString stringWithFormat:@"/%d", i]);
        [self waitForExpectations:@[done] timeout:30];
        for (int i = 0; i < 3; i++) {
            NSString *path = [NSString stringWithFormat:@"/%d", i];
            XCTAssertEqualObjects(results[([NSString stringWithFormat:@"new%d", i])], @{ @"path": path });
            XCTAssertEqualObjects(results[([NSString stringWithFormat:@"old%d", i])], cancel.boolValue ? (id)@(NSURLErrorCancelled) : @{ @"slow": path });
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// Before: an exception if the session became invalid between reading it and creating the task
- (void)testResetSessionWhileOtherThreadsStartRequests {
    HJHTTPSessionManager *manager = _manager;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(400, ^(size_t i) {
        if (i % 4 == 0) {
            [manager invalidateSessionCancelingTasks:i % 8 == 0 resetSession:YES];
            return;
        }
        dispatch_group_enter(group);
        [manager GET:@"/r" parameters:nil headers:nil progress:nil
             success:^(NSURLSessionDataTask *task, id answer) { dispatch_group_leave(group); }
             failure:^(NSURLSessionDataTask *task, NSError *error) { dispatch_group_leave(group); }];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"every request ends"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
}

- (void)testReleasedAfterInvalidation {
    __weak HJHTTPSessionManager *weakManager = nil;
    __weak HJNetworkConfig *weakConfig = nil;
    @autoreleasepool {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.baseUrl = _server.baseUrl;
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
        weakManager = manager;
        weakConfig = config;
        [self get:@"/r" with:manager headers:nil];
        [manager invalidateSessionCancelingTasks:NO resetSession:NO];
    }
    for (int i = 0; i < 100 && (weakManager || weakConfig); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    XCTAssertNil(weakManager);
    XCTAssertNil(weakConfig);
}

/// Before: the other server got the Host header of the first one
- (void)testRedirectDropsTheHostOfTheNode {
    NSString *host = [NSString stringWithFormat:@"localhost:%d", _server.port];
    HJTestServer *first = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"path": request.path }];
        if ([request.path isEqualToString:@"/end"]) return response;
        response.statusCode = 302;
        response.headers = @{ @"Location": [request.path isEqualToString:@"/relative"] ? @"/end" : [NSString stringWithFormat:@"http://%@/final", host] };
        return response;
    }];
    NSString *base = first.baseUrl;
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
    XCTAssertEqualObjects([self get:@"http://a.test/start" with:_manager headers:nil], @{ @"path": @"/final" });
    XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"a.test");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], host);
    XCTAssertEqualObjects([self get:@"http://a.test/relative" with:_manager headers:nil], @{ @"path": @"/end" });
    XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"a.test");
    
    // The block of the app is still asked, and has the last word
    __block NSString *seen = @"not asked";
    [_manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        seen = [request valueForHTTPHeaderField:@"Host"];
        NSMutableURLRequest *own = [request mutableCopy];
        [own setValue:@"own.test" forHTTPHeaderField:@"Host"];
        return own;
    }];
    [self get:@"http://a.test/start" with:_manager headers:nil];
    XCTAssertNil(seen);
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"own.test");
}

/// [M12] Bad DNS node with invalid url must not inject node.host as Host header.
- (void)testInvalidDNSNodeDoesNotInjectHostHeader {
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *original) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = @"http://[";
        node.host = @"spoofed.test";
        return node;
    };
    XCTAssertEqualObjects([self get:@"/z" with:_manager headers:nil], @{ @"path": @"/z" });
    XCTAssertNotEqualObjects(_server.requests.lastObject.headers[@"host"], @"spoofed.test");
}

/// [H3] HTTPDNS IP rewrite in HJHTTPSessionManager must isolate cookies by logical domain.
- (void)testHTTPDNSCookieIsolation {
    HJTestServer *cookieServer = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        if ([request.path isEqualToString:@"/login"]) {
            HJTestServerResponse *resp = [HJTestServerResponse JSON:@{ @"ok": @1 }];
            resp.headers = @{ @"Content-Type": @"application/json", @"Set-Cookie": @"token=secretA; Path=/" };
            return resp;
        }
        return [HJTestServerResponse JSON:@{ @"cookie": request.headers[@"cookie"] ?: @"" }];
    }];
    HJNetworkConfig *cfg = [HJNetworkConfig config];
    cfg.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.useDNS = YES;
    NSString *base = cookieServer.baseUrl;
    cfg.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURL *u = [NSURL URLWithString:url];
        if (![u.host isEqualToString:@"alpha.test"] && ![u.host isEqualToString:@"beta.test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"http://%@", u.host] withString:base];
        node.host = u.host;
        return node;
    };
    HJHTTPSessionManager *mgr = [HJHTTPSessionManager manager:cfg];
    XCTAssertEqualObjects([self get:@"http://alpha.test/login" with:mgr headers:nil], @{ @"ok": @1 });
    NSDictionary *alphaRes = [self get:@"http://alpha.test/check" with:mgr headers:nil];
    XCTAssertTrue([alphaRes[@"cookie"] containsString:@"token=secretA"]);
    NSDictionary *betaRes = [self get:@"http://beta.test/check" with:mgr headers:nil];
    XCTAssertFalse([betaRes[@"cookie"] containsString:@"token=secretA"], @"cookie leaked to beta.test");
    XCTAssertEqual([mgr.session.configuration.HTTPCookieStorage cookiesForURL:[NSURL URLWithString:base]].count, 0U);
    [mgr invalidateSessionCancelingTasks:YES resetSession:NO];
    [cookieServer stop];
}

/// Answers with the cookies it gets, /set with new ones, /away with a redirect
- (HJTestServer *)cookieServer {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"cookie": request.headers[@"cookie"] ?: @"" }];
        if ([request.path isEqualToString:@"/set"]) {
            response.headers = @{ @"Content-Type": @"application/json", @"Set-Cookie": @"new=1; Path=/, newsafe=1; Path=/; Secure" };
        } else if ([request.path isEqualToString:@"/away"]) {
            response = [HJTestServerResponse status:302 body:nil];
            response.headers = @{ @"Location": @"/check" };
        }
        return response;
    }];
}

/// Its addresses at `base` go to the server
- (HJHTTPSessionManager *)managerWithBase:(NSString *)base to:(HJTestServer *)server headers:(NSDictionary *)headers {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.sessionConfiguration.HTTPAdditionalHeaders = headers;
    config.useDNS = YES;
    NSString *address = server.baseUrl;
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        if ([url hasPrefix:address]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:base withString:address];
        node.host = [NSURL URLWithString:url].host;
        return node;
    };
    return [HJHTTPSessionManager manager:config];
}

- (void)storeCookies:(NSString *)cookies ofURL:(NSString *)url in:(HJHTTPSessionManager *)manager {
    NSURL *URL = [NSURL URLWithString:url];
    [manager.session.configuration.HTTPCookieStorage setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie": cookies } forURL:URL]
                                                         forURL:URL mainDocumentURL:nil];
}

/// A Secure cookie must not go over http because the address was https before DNS. The rest is as without DNS.
- (void)testCookiesFollowTheSchemeThatIsUsedWithDNS {
    HJTestServer *server = [self cookieServer];
    NSMutableArray<NSSet *> *stored = [NSMutableArray array];
    for (NSString *base in @[@"https://alpha.test", server.baseUrl]) {
        HJHTTPSessionManager *manager = [self managerWithBase:base to:server headers:nil];
        NSString *host = [NSURL URLWithString:base].host;
        [self storeCookies:@"safe=1; Path=/; Secure, plain=1; Path=/" ofURL:[NSString stringWithFormat:@"https://%@/", host] in:manager];
        for (NSString *path in @[@"/check", @"/away"]) {
            NSDictionary *answer = [self get:[base stringByAppendingString:path] with:manager headers:nil];
            XCTAssertEqualObjects(answer, @{ @"cookie": @"plain=1" }, @"%@%@", base, path);
        }
        [self get:[base stringByAppendingString:@"/set"] with:manager headers:nil];
        NSMutableSet *names = [NSMutableSet set];
        for (NSHTTPCookie *cookie in manager.session.configuration.HTTPCookieStorage.cookies) [names addObject:cookie.name];
        [stored addObject:names];
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
    XCTAssertEqualObjects(stored[0], stored[1]);
    XCTAssertTrue([stored[0] containsObject:@"new"]);
    [server stop];
}

/// Before: with DNS the cookies of the storage replaced it
- (void)testCookieHeaderOfTheSessionWithDNS {
    HJTestServer *server = [self cookieServer];
    NSMutableArray *seen = [NSMutableArray array];
    for (NSString *base in @[@"http://alpha.test", server.baseUrl]) {
        HJHTTPSessionManager *manager = [self managerWithBase:base to:server headers:@{ @"cookie": @"static=1" }];
        [self storeCookies:@"jar=1; Path=/" ofURL:[base stringByAppendingString:@"/"] in:manager];
        NSMutableArray *answers = [NSMutableArray array];
        for (NSString *path in @[@"/check", @"/away"]) {
            [answers addObject:[self get:[base stringByAppendingString:path] with:manager headers:nil]];
        }
        [answers addObject:[[self get:[base stringByAppendingString:@"/check"] with:manager headers:@{ @"Cookie": @"own=1" }][@"cookie"]
                            componentsSeparatedByString:@"; "].firstObject];
        [seen addObject:answers];
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
    XCTAssertEqualObjects(seen[0][0], @{ @"cookie": @"static=1" });
    XCTAssertEqualObjects(seen[0][2], @"own=1");
    XCTAssertEqualObjects(seen[0], seen[1], @"as without DNS");
    [server stop];
}

@end
