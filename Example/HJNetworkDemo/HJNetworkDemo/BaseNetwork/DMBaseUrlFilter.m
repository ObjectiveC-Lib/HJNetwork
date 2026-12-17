//
//  DMBaseUrlFilter.m
//  HJNetworkDemo
//
//  Created by navy on 2020/12/25.
//

#import "DMBaseUrlFilter.h"
#import "DMDemoServer.h"

@interface DMBaseUrlFilter ()
@property (nonatomic, strong) NSDictionary *arguments;
@end

@implementation DMBaseUrlFilter

+ (NSString *)baseUrl {
    return [DMDemoServer baseUrl];
}

+ (instancetype)filterWithArguments:(NSDictionary *)arguments {
    return [[self alloc] initWithArguments:arguments];
}

- (instancetype)initWithArguments:(NSDictionary *)arguments {
    self = [super init];
    if (self) {
        _arguments = arguments;
    }
    return self;
}

#pragma mark - HJUrlFilterProtocol

- (NSString *)filterUrl:(NSString *)originUrl withRequest:(HJCoreRequest *)request {
    NSURLComponents *components = [NSURLComponents componentsWithString:originUrl];
    if (!components || self.arguments.count == 0) return originUrl;
    NSString *query = AFQueryStringFromParameters(self.arguments);
    NSString *originQuery = components.percentEncodedQuery;
    components.percentEncodedQuery = originQuery.length > 0 ? [NSString stringWithFormat:@"%@&%@", originQuery, query] : query;
    return components.string;
}

@end
