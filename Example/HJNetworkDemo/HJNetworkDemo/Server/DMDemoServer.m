//
//  DMDemoServer.m
//  HJNetworkDemo
//

#import "DMDemoServer.h"
#import "HJTestServer.h"

@implementation DMDemoServer

+ (HJTestServer *)server {
    static HJTestServer *server = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
            return [self responseForRequest:request];
        }];
        NSAssert(server, @"The demo server could not be started");
    });
    return server;
}

+ (NSString *)baseUrl {
    return [[self server].baseUrl stringByAppendingString:@"/"];
}

+ (NSString *)urlWithPath:(NSString *)path {
    return [[self baseUrl] stringByAppendingString:path];
}

#pragma mark - Responses, on the queue of the server

+ (HJTestServerResponse *)responseForRequest:(HJTestServerRequest *)request {
    NSArray<NSString *> *parts = [request.path componentsSeparatedByString:@"/"];   // "/status/503": "", "status", "503"
    NSString *name = parts.count > 1 ? parts[1] : @"";
    NSString *value = parts.count > 2 ? parts[2] : @"";
    NSDictionary<NSString *, NSString *> *args = [self argumentsOfQuery:request.query];
    
    if ([@[@"get", @"post", @"put", @"patch", @"delete", @"anything"] containsObject:name]) {
        return [HJTestServerResponse JSON:[self contentOfRequest:request arguments:args]];
    }
    if ([name isEqualToString:@"headers"]) return [HJTestServerResponse JSON:@{ @"headers": request.headers }];
    if ([name isEqualToString:@"uuid"]) return [HJTestServerResponse JSON:@{ @"uuid": NSUUID.UUID.UUIDString }];
    if ([name isEqualToString:@"status"]) return [HJTestServerResponse status:value.integerValue body:nil];
    if ([name isEqualToString:@"delay"]) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:[self contentOfRequest:request arguments:args]];
        response.delay = value.doubleValue;
        return response;
    }
    if ([name isEqualToString:@"flaky"]) {
        static NSCountedSet *attempts = nil;    // only this queue uses it
        if (!attempts) attempts = [NSCountedSet set];
        [attempts addObject:args[@"id"] ?: @""];
        if ([attempts countForObject:args[@"id"] ?: @""] <= value.integerValue) return [HJTestServerResponse status:503 body:nil];
        return [HJTestServerResponse JSON:[self contentOfRequest:request arguments:args]];
    }
    if ([name isEqualToString:@"basic-auth"]) {
        NSString *password = parts.count > 3 ? parts[3] : @"";
        NSData *expected = [[NSString stringWithFormat:@"%@:%@", value, password] dataUsingEncoding:NSUTF8StringEncoding];
        BOOL isRight = [request.headers[@"authorization"] isEqualToString:
                        [@"Basic " stringByAppendingString:[expected base64EncodedStringWithOptions:0]]];
        return isRight ? [HJTestServerResponse JSON:@{ @"authenticated": @YES }] : [HJTestServerResponse status:401 body:nil];
    }
    if ([name isEqualToString:@"response-headers"]) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:args];
        NSMutableDictionary *headers = [response.headers mutableCopy];
        [headers addEntriesFromDictionary:args];
        response.headers = headers;
        return response;
    }
    if ([name isEqualToString:@"xml"]) {
        return [self text:@"<?xml version=\"1.0\"?><note><to>HJNetwork</to></note>" type:@"application/xml"];
    }
    if ([name isEqualToString:@"html"]) {
        return [self text:@"<html><head><meta name='viewport' content='width=device-width'><title>HJNetwork</title></head>"
                "<body><h1>HJNetwork</h1><img src='/image' width='100%'></body></html>" type:@"text/html; charset=utf-8"];
    }
    if ([name isEqualToString:@"image"]) {
        NSString *path = [NSBundle.mainBundle pathForResource:@"head" ofType:@"jpeg"];
        return [self file:[NSData dataWithContentsOfFile:path] type:@"image/jpeg" request:request seconds:0];
    }
    if ([name isEqualToString:@"file"]) {
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)MAX(value.integerValue, 0)];
        uint8_t *bytes = data.mutableBytes;
        for (NSUInteger i = 0; i < data.length; i++) bytes[i] = 'a' + i % 26;
        return [self file:data type:@"application/octet-stream" request:request seconds:args[@"seconds"].doubleValue];
    }
    return [HJTestServerResponse status:404 body:nil];
}

+ (NSDictionary *)contentOfRequest:(HJTestServerRequest *)request arguments:(NSDictionary *)arguments {
    NSMutableDictionary *content = [NSMutableDictionary dictionary];
    content[@"method"] = request.method;
    content[@"args"] = arguments;
    content[@"headers"] = request.headers;
    content[@"length"] = @(request.body.length);
    if ([request.headers[@"content-type"] hasPrefix:@"application/json"]) {
        content[@"json"] = [NSJSONSerialization JSONObjectWithData:request.body options:0 error:NULL];
    }
    return content;
}

+ (NSDictionary<NSString *, NSString *> *)argumentsOfQuery:(NSString *)query {
    NSMutableDictionary *arguments = [NSMutableDictionary dictionary];
    NSURLComponents *components = [NSURLComponents new];
    components.percentEncodedQuery = query;
    for (NSURLQueryItem *item in components.queryItems) arguments[item.name] = item.value ?: @"";
    return arguments;
}

+ (HJTestServerResponse *)text:(NSString *)text type:(NSString *)type {
    HJTestServerResponse *response = [HJTestServerResponse text:text];
    response.headers = @{ @"Content-Type": type };
    return response;
}

/// The whole file, or what is asked for with `Range: bytes=100-`
+ (HJTestServerResponse *)file:(NSData *)data type:(NSString *)type request:(HJTestServerRequest *)request seconds:(NSTimeInterval)seconds {
    NSUInteger length = data.length, from = 0;
    NSString *range = request.headers[@"range"];
    if ([range hasPrefix:@"bytes="]) from = (NSUInteger)[range substringFromIndex:6].longLongValue;
    if (from > 0 && from >= length) return [HJTestServerResponse status:416 body:nil];
    
    NSMutableDictionary *headers = [@{ @"Content-Type": type, @"Accept-Ranges": @"bytes" } mutableCopy];
    headers[@"ETag"] = [NSString stringWithFormat:@"\"%lu\"", (unsigned long)length];
    if (range) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", (unsigned long)from, (unsigned long)length - 1, (unsigned long)length];
    
    HJTestServerResponse *response = [HJTestServerResponse status:range ? 206 : 200 body:[data subdataWithRange:NSMakeRange(from, length - from)]];
    response.headers = headers;
    response.duration = length > 0 ? seconds * (length - from) / length : 0;
    return response;
}

@end
