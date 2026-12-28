//
//  HJTestServer.m
//  HJNetwork
//

#import "HJTestServer.h"
#import <Network/Network.h>
#import <Security/Security.h>

/// Self-signed certificate and key made for these tests only, password "test"
static NSString *const kIdentityP12 = @"MIIDYgIBAzCCAygGCSqGSIb3DQEHAaCCAxkEggMVMIIDETCCAgcGCSqGSIb3DQEHBqCCAfgwggH0AgEAMIIB7QYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYwDgQI3Bu2/Cgqo+UCAggAgIIBwCj3lQ4BWOff391i0ysyIhkPsuzy6+rr1opnM1qtNjzXn7U5VvHBtQMExvFba3k2lpX3otXMOWZAvE7j+mfJvFZgsN54OAtIyZTODJwU7fcW3Gu3ii/R/2DXUHmPrOBoMAtf/yTnU+fG0OHit7L5N+pXLKpUQR3PcOFqO9HomZHjO3kkuSu1WOLhBWPAMrsaPBDjhLY2qyiiwuPMXKtwx8MZ7YpkaZ3Z6AniBIOImwDUhGdX+HaFBHC2UG/qzafwlB+tlfL0d41gyjxu7mRSJBkpqcSZqMyC48Psa59TwEXkDFEteXNhleTV5/kkl2XNXEvuiR+vwEtrVfy3g0cQ7JEblBl7gCeuZQeZ2hAJhKzzuJBi716j20pCJebOnETmPaGY1blmIl4tHYiBPHOg/c/xE0jMkJErva4s7fgl6ZuNUpUtLguBh+UmTYrWbPKNb08AshJGF3VsQlLoiM0aViAOrMMnhCKJxMAxNLwAdhVoYVDq3bneJZA9jYDmd8MUT+GM21f0CkCS1kkPlUm64fAVMIYHVuz/sDvGbdAE3wp+8+76N+5S0hW1M+E2zTFDzEmABunaV3gqfOHkXMhsG7kwggECBgkqhkiG9w0BBwGggfQEgfEwge4wgesGCyqGSIb3DQEMCgECoIG0MIGxMBwGCiqGSIb3DQEMAQMwDgQIgHTQxO6dCsoCAggABIGQrgrZafbvAgoVxh4KA4sfXboeLhd2tfCnYahtzVqId4c4dSDESXQ1rvyMeYsIwn5wTqBg9ojKE57BF+6yZ6DfKi5z245aJDjHmOxfZpltOU54Y+GhcP2l9CYH4OjyKO8OJKwbXJl2uharhKrsjhRJYRzUQJw+0urH+bukA1W74Sk62O20CuUdYm2+zDf18gtjMSUwIwYJKoZIhvcNAQkVMRYEFOveLssC4l4+TKg1CrzMLqWmTLTZMDEwITAJBgUrDgMCGgUABBRTjn+smimNM/aSKZvbEn0lrvzE/gQIDRWaSIwkyl0CAggA";
static NSString *const kFingerprint = @"D6:38:FD:6A:D3:C8:9D:3B:FA:C3:10:85:4D:7A:69:87:E4:3D:65:20:C8:69:6A:A5:C2:F7:09:C6:3F:24:ED:DF";

@implementation HJTestServerRequest
@end

@implementation HJTestServerResponse

+ (instancetype)status:(NSInteger)statusCode body:(NSData *)body {
    HJTestServerResponse *response = [self new];
    response.statusCode = statusCode;
    response.headers = @{};
    response.body = body ?: [NSData data];
    response.truncateAt = NSUIntegerMax;
    return response;
}

+ (instancetype)text:(NSString *)text {
    return [self status:200 body:[text dataUsingEncoding:NSUTF8StringEncoding]];
}

+ (instancetype)JSON:(id)object {
    HJTestServerResponse *response = [self status:200 body:[NSJSONSerialization dataWithJSONObject:object options:0 error:nil]];
    response.headers = @{ @"Content-Type": @"application/json" };
    return response;
}

@end

@implementation HJTestServer {
    nw_listener_t _listener;
    dispatch_queue_t _queue;
    HJTestServerHandler _handler;
    NSMutableArray<HJTestServerRequest *> *_requests;
}

+ (NSString *)certificateFingerprint {
    return kFingerprint;
}

+ (instancetype)serverWithHandler:(HJTestServerHandler)handler {
    return [[self alloc] initWithTLS:NO handler:handler];
}

+ (instancetype)TLSServerWithHandler:(HJTestServerHandler)handler {
    return [[self alloc] initWithTLS:YES handler:handler];
}

static sec_identity_t HJTestIdentity(void) {
    NSData *p12 = [[NSData alloc] initWithBase64EncodedString:kIdentityP12 options:0];
    CFArrayRef items = NULL;
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)p12,
                                      (__bridge CFDictionaryRef)@{ (id)kSecImportExportPassphrase: @"test" },
                                      &items);
    NSArray *result = CFBridgingRelease(items);
    if (status != errSecSuccess || result.count == 0) {
        NSLog(@"HJTestServer: cannot import the identity, %d", (int)status);
        return nil;
    }
    return sec_identity_create((__bridge SecIdentityRef)result[0][(id)kSecImportItemIdentity]);
}

- (instancetype)initWithTLS:(BOOL)useTLS handler:(HJTestServerHandler)handler {
    self = [super init];
    if (!self) return nil;
    
    _handler = [handler copy];
    _requests = [NSMutableArray array];
    _queue = dispatch_queue_create("com.hj.test.server", DISPATCH_QUEUE_SERIAL);
    
    nw_parameters_configure_protocol_block_t TLS = NW_PARAMETERS_DISABLE_PROTOCOL;
    if (useTLS) {
        sec_identity_t identity = HJTestIdentity();
        if (!identity) return nil;
        TLS = ^(nw_protocol_options_t options) {
            sec_protocol_options_set_local_identity(nw_tls_copy_sec_protocol_options(options), identity);
        };
    }
    nw_parameters_t parameters = nw_parameters_create_secure_tcp(TLS, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_local_endpoint(parameters, nw_endpoint_create_host("127.0.0.1", "0"));
    _listener = nw_listener_create(parameters);
    if (!_listener) return nil;
    
    __weak typeof(self) weakSelf = self;
    dispatch_semaphore_t started = dispatch_semaphore_create(0);
    __block BOOL ready = NO;
    nw_listener_set_queue(_listener, _queue);
    nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, nw_error_t error) {
        if (state == nw_listener_state_ready) ready = YES;
        if (state == nw_listener_state_ready || state == nw_listener_state_failed) dispatch_semaphore_signal(started);
    });
    nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t connection) {
        [weakSelf accept:connection];
    });
    nw_listener_start(_listener);
    dispatch_semaphore_wait(started, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
    if (!ready) return nil;
    
    _port = nw_listener_get_port(_listener);
    _baseUrl = [NSString stringWithFormat:@"%@://127.0.0.1:%d", useTLS ? @"https" : @"http", _port];
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)stop {
    if (_listener) nw_listener_cancel(_listener);
}

- (NSArray<HJTestServerRequest *> *)requests {
    @synchronized (_requests) {
        return [_requests copy];
    }
}

#pragma mark - Connection, one request each

- (void)accept:(nw_connection_t)connection {
    nw_connection_set_queue(connection, _queue);
    nw_connection_start(connection);
    [self receive:connection buffer:[NSMutableData data]];
}

- (void)receive:(nw_connection_t)connection buffer:(NSMutableData *)buffer {
    nw_connection_receive(connection, 1, 1 << 20, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
        if (content) {
            dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *bytes, size_t size) {
                [buffer appendBytes:bytes length:size];
                return true;
            });
        }
        HJTestServerRequest *request = [self parse:buffer];
        if (request) {
            @synchronized (self->_requests) {
                [self->_requests addObject:request];
            }
            [self send:self->_handler(request) to:connection];
        } else if (complete || error) {
            nw_connection_cancel(connection);
        } else {
            [self receive:connection buffer:buffer];
        }
    });
}

/// nil until the whole request has arrived
- (HJTestServerRequest *)parse:(NSData *)buffer {
    NSRange end = [buffer rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, buffer.length)];
    if (end.location == NSNotFound) return nil;
    
    NSString *head = [[NSString alloc] initWithData:[buffer subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
    NSArray<NSString *> *lines = [head componentsSeparatedByString:@"\r\n"];
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    for (NSString *line in [lines subarrayWithRange:NSMakeRange(1, lines.count - 1)]) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        headers[[line substringToIndex:colon.location].lowercaseString] =
        [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    
    // Copied only at the end, not for each part that arrives: see HJTestLength for what many large copies do
    NSUInteger length = buffer.length - NSMaxRange(end);
    BOOL isChunked = [headers[@"transfer-encoding"] isEqualToString:@"chunked"];
    if (isChunked) {
        NSData *last = [NSData dataWithBytes:"0\r\n\r\n" length:5];
        if (length < last.length || ![[buffer subdataWithRange:NSMakeRange(buffer.length - last.length, last.length)] isEqualToData:last]) return nil;
    } else if (length < (NSUInteger)[headers[@"content-length"] integerValue]) {
        return nil;
    }
    NSData *body = [buffer subdataWithRange:NSMakeRange(NSMaxRange(end), length)];
    if (isChunked) {
        body = [self decodeChunks:body];
        if (!body) return nil;
    }
    
    NSArray<NSString *> *start = [lines[0] componentsSeparatedByString:@" "];
    NSRange mark = [start[1] rangeOfString:@"?"];
    HJTestServerRequest *request = [HJTestServerRequest new];
    request.method = start[0];
    request.path = mark.location == NSNotFound ? start[1] : [start[1] substringToIndex:mark.location];
    request.query = mark.location == NSNotFound ? nil : [start[1] substringFromIndex:mark.location + 1];
    request.headers = headers;
    request.body = body;
    return request;
}

- (NSData *)decodeChunks:(NSData *)data {
    NSMutableData *body = [NSMutableData data];
    NSData *newline = [NSData dataWithBytes:"\r\n" length:2];
    NSUInteger position = 0;
    while (YES) {
        NSRange line = [data rangeOfData:newline options:0 range:NSMakeRange(position, data.length - position)];
        if (line.location == NSNotFound) return nil;
        NSString *hex = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(position, line.location - position)]
                                              encoding:NSUTF8StringEncoding];
        NSUInteger size = strtoul(hex.UTF8String, NULL, 16);
        if (NSMaxRange(line) + size + 2 > data.length) return nil;
        if (size == 0) return body;
        [body appendData:[data subdataWithRange:NSMakeRange(NSMaxRange(line), size)]];
        position = NSMaxRange(line) + size + 2;
    }
}

- (void)send:(HJTestServerResponse *)response to:(nw_connection_t)connection {
    NSMutableString *head = [NSMutableString stringWithFormat:@"HTTP/1.1 %ld Test\r\nContent-Length: %lu\r\nConnection: close\r\n",
                             (long)response.statusCode, (unsigned long)response.body.length];
    [response.headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        [head appendFormat:@"%@: %@\r\n", name, value];
    }];
    [head appendString:@"\r\n"];
    
    NSMutableData *data = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (response.duration > 0 && response.body.length > 0) {
        [self sendSlowly:response head:data to:connection];
        return;
    }
    [data appendData:[response.body subdataWithRange:NSMakeRange(0, MIN(response.truncateAt, response.body.length))]];
    dispatch_data_t content = dispatch_data_create(data.bytes, data.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    BOOL isTruncated = response.truncateAt < response.body.length;
    dispatch_queue_t queue = _queue;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(response.delay * NSEC_PER_SEC)), _queue, ^{
        if (isTruncated) {
            // Closed a little later: NSURLSession drops the data that it has not delivered when the connection ends
            nw_connection_send(connection, content, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, false, ^(nw_error_t error) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), queue, ^{ nw_connection_cancel(connection); });
            });
            return;
        }
        [self sendLast:content to:connection];
    });
}

- (void)sendLast:(dispatch_data_t)content to:(nw_connection_t)connection {
    nw_connection_send(connection, content, NW_CONNECTION_FINAL_MESSAGE_CONTEXT, true, ^(nw_error_t error) {
        // The client closes after the answer. Without the cancel the socket stays open for good.
        nw_connection_receive(connection, 1, 1, ^(dispatch_data_t rest, nw_content_context_t context, bool complete, nw_error_t error) {
            nw_connection_cancel(connection);
        });
    });
}

- (void)sendSlowly:(HJTestServerResponse *)response head:(NSData *)head to:(nw_connection_t)connection {
    NSMutableData *data = [head mutableCopy];
    [data appendData:response.body];
    NSTimeInterval interval = 0.05;
    NSUInteger size = MAX((NSUInteger)(data.length * interval / response.duration), 1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(response.delay * NSEC_PER_SEC)), _queue, ^{
        [self sendPiecesOf:data from:0 size:size interval:interval to:connection];
    });
}

- (void)sendPiecesOf:(NSData *)data from:(NSUInteger)from size:(NSUInteger)size interval:(NSTimeInterval)interval to:(nw_connection_t)connection {
    NSUInteger length = MIN(size, data.length - from);
    dispatch_data_t piece = dispatch_data_create((const uint8_t *)data.bytes + from, length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    if (from + length == data.length) {
        [self sendLast:piece to:connection];
        return;
    }
    dispatch_queue_t queue = _queue;
    // The context of the last piece: another one would keep that piece waiting for the end of this message
    nw_connection_send(connection, piece, NW_CONNECTION_FINAL_MESSAGE_CONTEXT, false, ^(nw_error_t error) {
        if (error) {
            nw_connection_cancel(connection);
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), queue, ^{
            [self sendPiecesOf:data from:from + length size:size interval:interval to:connection];
        });
    });
}

@end
