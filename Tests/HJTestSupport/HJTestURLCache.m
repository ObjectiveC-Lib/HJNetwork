//
//  HJTestURLCache.m
//  HJNetwork
//

#import "HJTestURLCache.h"
#import "HJTestServer.h"

NSURLSessionConfiguration *HJTestCachingConfiguration(void) {
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:10 << 20 diskCapacity:0 diskPath:nil];
    return configuration;
}

/// Tells which domain it was asked for. /move leads to a page of the domain, /away to `away`. All of it can be cached.
static HJTestServer *HJTestCachingServer(NSString *away) {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        NSString *host = request.headers[@"host"] ?: @"", *location = nil;
        if ([request.path isEqualToString:@"/move"]) location = [@"/moved?" stringByAppendingString:host];
        if ([request.path isEqualToString:@"/away"]) location = away;
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"host": host, @"query": request.query ?: @"" }];
        NSMutableDictionary *headers = [@{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600" } mutableCopy];
        if (location) {
            response.statusCode = 301;
            headers[@"Location"] = location;
        }
        if ([request.path isEqualToString:@"/secret"]) headers[@"Cache-Control"] = @"no-store";
        if ([request.path isEqualToString:@"/star"]) headers[@"Vary"] = @"Accept, *";
        if ([request.path isEqualToString:@"/vary"]) headers[@"Vary"] = @"X-Kind";
        if (request.headers[@"if-none-match"] || request.headers[@"if-modified-since"]) {
            response.statusCode = 304;
            response.body = NSData.data;
        }
        if (request.headers[@"x-empty"]) response.body = NSData.data;
        response.headers = headers;
        return response;
    }];
}

static NSURLRequest *HJTestRequestOf(NSString *base, NSString *path) {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
}

NSArray<NSString *> *HJTestURLCacheProblems(NSURLCache *cache, BOOL usesCache, void (^useNode)(NSString *), HJTestURLCacheGet get) {
    NSMutableArray *problems = [NSMutableArray array];
    HJTestServer *other = HJTestCachingServer(nil);
    HJTestServer *server = HJTestCachingServer([other.baseUrl stringByAppendingString:@"/end"]);
    // An IP address, and another domain, for which the cookies are not kept apart
    NSString *localhost = [server.baseUrl stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    for (NSString *node in @[server.baseUrl, localhost]) {
        [cache removeAllCachedResponses];
        useNode(node);
        void (^check)(BOOL, NSString *) = ^(BOOL isRight, NSString *problem) {
            if (!isRight) [problems addObject:[NSString stringWithFormat:@"%@: %@", node, problem]];
        };
        
        // What an earlier version has left
        NSURLRequest *old = HJTestRequestOf(node, @"/old");
        NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:old.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                           headerFields:@{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600" }];
        [cache storeCachedResponse:[[NSCachedURLResponse alloc] initWithResponse:response data:[@"{\"host\":\"old\"}" dataUsingEncoding:NSUTF8StringEncoding]]
                        forRequest:old];
        check([cache cachedResponseForRequest:old] != nil, @"the test could not store anything");
        
        for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
            NSString *base = [@"http://" stringByAppendingString:host];
            for (NSString *path in @[@"/me", @"/old"]) {
                NSDictionary *answer = get([base stringByAppendingString:path]);
                check([answer[@"host"] isEqual:host], [NSString stringWithFormat:@"%@%@ got %@", host, path, answer]);
            }
            NSDictionary *moved = get([base stringByAppendingString:@"/move"]);
            check([moved[@"host"] isEqual:host] && [moved[@"query"] isEqual:host], [NSString stringWithFormat:@"%@/move got %@", host, moved]);
            [NSThread sleepForTimeInterval:0.3];    // the system stores it later
        }
        for (NSString *path in @[@"/me", @"/move", @"/moved?a.test", @"/moved?b.test"]) {
            check([cache cachedResponseForRequest:HJTestRequestOf(node, path)] == nil, [path stringByAppendingString:@" was stored"]);
        }
        if (!usesCache) continue;
        
        // A redirect that leaves the node, and a request without one: as if there was no DNS
        NSUInteger count = other.requests.count;
        for (int i = 0; i < 2; i++) {
            NSDictionary *answer = get(@"http://a.test/away");
            check([other.baseUrl hasSuffix:answer[@"host"] ?: @"none"], [NSString stringWithFormat:@"/away got %@", answer]);
            [NSThread sleepForTimeInterval:0.3];
        }
        check(other.requests.count == count + 1, @"the answer after a redirect to another server was not cached");
        
        count = server.requests.count;
        for (int i = 0; i < 2; i++) {
            get([server.baseUrl stringByAppendingString:@"/direct"]);
            [NSThread sleepForTimeInterval:0.3];
        }
        check(server.requests.count == count + 1, @"an answer without a node was not cached");
    }
    [server stop];
    [other stop];
    return problems;
}

NSArray<NSString *> *HJTestURLCacheOfDomainProblems(void (^useNode)(NSString *), HJTestURLCacheLoad load) {
    NSMutableArray *problems = [NSMutableArray array];
    HJTestServer *other = HJTestCachingServer(nil);
    HJTestServer *server = HJTestCachingServer([other.baseUrl stringByAppendingString:@"/end"]);
    // The port is not that of the server, so nothing can answer if the domain is asked instead of the node
    useNode(server.baseUrl);
    NSString *a = @"http://a.test:9", *b = @"http://b.test:9";
    
    NSDictionary *(^send)(NSString *, NSDictionary *) = ^(NSString *url, NSDictionary *headers) {
        return load(url, NSURLRequestUseProtocolCachePolicy, headers) ?: @{};
    };
    // `host` is nil if nothing may be found
    void (^find)(NSString *, NSDictionary *, NSString *) = ^(NSString *url, NSDictionary *headers, NSString *host) {
        NSUInteger count = server.requests.count + other.requests.count;
        NSDictionary *answer = load(url, NSURLRequestReturnCacheDataDontLoad, headers);
        BOOL isRight = host ? [answer[@"host"] isEqual:host] : [answer[@"code"] isEqual:@(NSURLErrorResourceUnavailable)];
        if (!isRight) [problems addObject:[NSString stringWithFormat:@"%@ found %@", url, answer]];
        if (server.requests.count + other.requests.count != count) [problems addObject:[NSString stringWithFormat:@"%@ was sent", url]];
    };
    
    NSString *hostOfA = send([a stringByAppendingString:@"/me"], @{})[@"host"];
    if (![hostOfA hasPrefix:@"a.test"]) [problems addObject:[NSString stringWithFormat:@"/me got %@", hostOfA]];
    find([a stringByAppendingString:@"/me"], @{}, hostOfA);
    find([b stringByAppendingString:@"/me"], @{}, nil);
    find([server.baseUrl stringByAppendingString:@"/me"], @{}, nil);
    // Each has its own
    NSString *hostOfB = send([b stringByAppendingString:@"/me"], @{})[@"host"];
    find([b stringByAppendingString:@"/me"], @{}, hostOfB);
    find([a stringByAppendingString:@"/me"], @{}, hostOfA);
    
    for (NSString *path in @[@"/secret", @"/star"]) {
        send([a stringByAppendingString:path], @{});
        find([a stringByAppendingString:path], @{}, nil);
    }
    
    // The app asks whether its copy is still right. The answer has no content, and must not replace the one that is stored. The
    // system does not store any other answer without content either.
    for (NSDictionary *condition in @[@{ @"If-None-Match": @"\"1\"" }, @{ @"If-Modified-Since": @"Sun, 27 Dec 2026 00:00:00 GMT" }, @{ @"X-Empty": @"1" }]) {
        NSUInteger count = server.requests.count;
        NSDictionary *answer = send([a stringByAppendingString:@"/me"], condition);
        if (answer[@"host"] || server.requests.count != count + 1) [problems addObject:[NSString stringWithFormat:@"%@ got %@", condition, answer]];
        find([a stringByAppendingString:@"/me"], @{}, hostOfA);
        // Nothing to find if there was nothing before
        NSString *new = [NSString stringWithFormat:@"%@/new?%@", a, condition.allKeys.firstObject];
        send(new, condition);
        find(new, @{}, nil);
    }
    
    // Only the last URL is stored
    send([a stringByAppendingString:@"/move"], @{});
    NSString *moved = [@"/moved?" stringByAppendingString:hostOfA ?: @""];
    find([a stringByAppendingString:moved], @{}, hostOfA);
    find([b stringByAppendingString:moved], @{}, nil);
    find([a stringByAppendingString:@"/move"], @{}, nil);
    
    // Without the node, as the system does it
    send([a stringByAppendingString:@"/away"], @{});
    [NSThread sleepForTimeInterval:0.3];
    find([other.baseUrl stringByAppendingString:@"/end"], @{}, [other.baseUrl substringFromIndex:7]);
    find([a stringByAppendingString:@"/away"], @{}, nil);
    find([a stringByAppendingString:@"/end"], @{}, nil);
    
    // With other headers than the answer was made for the system connects, whatever the policy says. To the domain, which has no
    // server here: the answer that is stored must not be used, and nothing is stored for the node.
    send([a stringByAppendingString:@"/vary"], @{ @"X-Kind": @"1" });
    find([a stringByAppendingString:@"/vary"], @{ @"X-Kind": @"1" }, hostOfA);
    NSUInteger count = server.requests.count;
    NSDictionary *answer = load([a stringByAppendingString:@"/vary"], NSURLRequestReturnCacheDataDontLoad, @{ @"X-Kind": @"2" });
    if (!answer[@"code"] || server.requests.count != count) [problems addObject:[NSString stringWithFormat:@"/vary with another header got %@", answer]];
    
    [server stop];
    [other stop];
    return problems;
}

NSString *HJTestNodeOfHostInURL(NSString *url, NSString **host) {
    NSURLComponents *components = [NSURLComponents componentsWithString:url];
    BOOL isIP = [components.host isEqualToString:@"127.0.0.1"];
    *host = isIP ? nil : components.port ? [NSString stringWithFormat:@"%@:%@", components.host, components.port] : components.host;
    if (!isIP || !components.user || components.password) return url;
    *host = components.user;
    components.user = nil;
    return components.string;
}

NSArray<NSString *> *HJTestURLCacheOfHostInURLProblems(NSURLCache *cache, NSURLCache *clientCache, HJTestURLCacheLoad load) {
    NSMutableArray *problems = [NSMutableArray array];
    HJTestServer *other = HJTestCachingServer(nil);
    HJTestServer *server = HJTestCachingServer([other.baseUrl stringByAppendingString:@"/end"]);
    NSString *(^urlOf)(NSString *, NSString *) = ^(NSString *user, NSString *path) {
        return [NSString stringWithFormat:@"http://%@@%@%@", user, [server.baseUrl substringFromIndex:7], path];
    };
    void (^check)(BOOL, NSString *) = ^(BOOL isRight, NSString *problem) {
        if (!isRight) [problems addObject:problem];
    };
    NSCachedURLResponse *(^stored)(NSString *) = ^(NSString *url) {
        return [cache cachedResponseForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    };
    
    // What an earlier version has left
    NSString *address = [server.baseUrl stringByAppendingString:@"/me"];
    NSData *old = [@"{\"host\":\"old\"}" dataUsingEncoding:NSUTF8StringEncoding];
    NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:address] statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                       headerFields:@{ @"Content-Type": @"application/json", @"Cache-Control": @"max-age=600" }];
    [cache storeCachedResponse:[[NSCachedURLResponse alloc] initWithResponse:response data:old]
                    forRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:address]]];
    check(stored(address) != nil, @"the test could not store anything");
    
    void (^findNothing)(void) = ^{
        NSUInteger count = server.requests.count;
        for (NSString *host in @[@"a.test", @"b.test"]) {
            NSDictionary *answer = load(urlOf(host, @"/me"), NSURLRequestReturnCacheDataDontLoad, @{});
            check([answer isEqual:@{ @"code": @(NSURLErrorResourceUnavailable) }], [NSString stringWithFormat:@"%@ found %@", host, answer]);
        }
        check(server.requests.count == count, @"a request that may not load was sent");
    };
    findNothing();
    for (NSNumber *policy in @[@(NSURLRequestUseProtocolCachePolicy), @(NSURLRequestReturnCacheDataElseLoad)]) {
        for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
            NSUInteger count = server.requests.count;
            NSDictionary *answer = load(urlOf(host, @"/me"), policy.unsignedIntegerValue, @{});
            check([answer[@"host"] isEqual:host] && server.requests.count == count + 1,
                  [NSString stringWithFormat:@"%@ with policy %@ got %@", host, policy, answer]);
            [NSThread sleepForTimeInterval:0.1];    // the system stores it later
        }
    }
    findNothing();
    if (clientCache != cache) check([stored(address).data isEqualToData:old], @"the answer was stored under the URL of the node");
    NSURLRequest *client = [NSURLRequest requestWithURL:[NSURL URLWithString:address]];
    if (clientCache) check([clientCache cachedResponseForRequest:client] != nil, @"the system did not store what the protocol delivered");
    for (NSString *host in @[@"a.test", @"b.test"]) check(stored(urlOf(host, @"/me")) == nil, @"the answer was stored under the original URL");
    
    // A redirect that stays there, and one that leaves it: as if there was no DNS
    for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
        NSUInteger count = server.requests.count;
        NSDictionary *answer = load(urlOf(host, @"/move"), NSURLRequestUseProtocolCachePolicy, @{});
        check([answer[@"host"] isEqual:host] && [answer[@"query"] isEqual:host] && server.requests.count == count + 2,
              [NSString stringWithFormat:@"%@/move got %@", host, answer]);
        [NSThread sleepForTimeInterval:0.1];
        for (NSString *path in @[@"/move", [@"/moved?" stringByAppendingString:host]]) {
            check(clientCache == cache || (!stored([server.baseUrl stringByAppendingString:path]) && !stored(urlOf(host, path))),
                  [path stringByAppendingString:@" was stored"]);
        }
    }
    NSUInteger count = other.requests.count;
    for (int i = 0; i < 2; i++) {
        NSDictionary *answer = load(urlOf(@"a.test", @"/away"), NSURLRequestUseProtocolCachePolicy, @{});
        check([other.baseUrl hasSuffix:answer[@"host"] ?: @"none"], [NSString stringWithFormat:@"/away got %@", answer]);
        [NSThread sleepForTimeInterval:0.3];
    }
    // The system finds nothing for a protocol whose cache is that of the client, also without a node
    BOOL usesCache = clientCache != cache;
    check(!usesCache || other.requests.count == count + 1, @"the answer after a redirect to another server was not cached");
    
    // No other domain: only a user with a password, or the host of the URL itself, whatever its case is
    NSString *upper = [server.baseUrl stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"LOCALHOST"];
    for (NSString *url in @[urlOf(@"user:password", @"/user"), [server.baseUrl stringByAppendingString:@"/plain"], [upper stringByAppendingString:@"/same"]]) {
        NSUInteger count = server.requests.count;
        for (int i = 0; i < 2; i++) {
            load(url, NSURLRequestUseProtocolCachePolicy, @{});
            [NSThread sleepForTimeInterval:0.3];
        }
        check(!usesCache || server.requests.count == count + 1, [NSString stringWithFormat:@"%@ was sent %d times", url, (int)(server.requests.count - count)]);
    }
    [server stop];
    [other stop];
    return problems;
}
