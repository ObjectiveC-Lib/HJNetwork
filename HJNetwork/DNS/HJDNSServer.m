//
//  HJDNSServer.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJDNSServer.h"

@implementation HJDNSServer

+ (instancetype)serverWithURL:(NSString *)url {
    NSURL *parsed = url ? [NSURL URLWithString:url] : nil;
    NSRange separator = url ? [url rangeOfString:@"://"] : NSMakeRange(NSNotFound, 0);
    if (parsed.host.length == 0 || parsed.scheme.length == 0 || separator.location == NSNotFound) return nil;
    
    NSUInteger start = NSMaxRange(separator);
    NSRange end = [url rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"]
                                       options:0 range:NSMakeRange(start, url.length - start)];
    NSUInteger length = (end.location == NSNotFound ? url.length : end.location) - start;
    NSString *authority = [url substringWithRange:NSMakeRange(start, length)];
    
    HJDNSServer *server = [self new];
    server.scheme = parsed.scheme;
    NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) server.userInfo = [authority substringToIndex:at.location];
    server.host = parsed.host;
    server.port = parsed.port ? [NSString stringWithFormat:@":%@", parsed.port] : @"";
    server.rest = [url substringFromIndex:start + length];
    return server;
}

- (NSString *)keyWithoutPort {
    BOOL isIPv6 = [self.host containsString:@":"];
    return [NSString stringWithFormat:isIPv6 ? @"%@://[%@]" : @"%@://%@", self.scheme.lowercaseString, self.host.lowercaseString];
}

- (BOOL)hasDefaultPort {
    NSString *scheme = self.scheme.lowercaseString;
    return ([scheme isEqualToString:@"https"] && [self.port isEqualToString:@":443"])
        || ([scheme isEqualToString:@"http"] && [self.port isEqualToString:@":80"]);
}

- (NSString *)key {
    return self.hasDefaultPort ? self.keyWithoutPort : [self.keyWithoutPort stringByAppendingString:self.port];
}

- (NSString *)hostHeader {
    NSString *host = [self.host containsString:@":"] ? [NSString stringWithFormat:@"[%@]", self.host] : self.host;
    return self.hasDefaultPort ? host : [host stringByAppendingString:self.port];
}

@end
