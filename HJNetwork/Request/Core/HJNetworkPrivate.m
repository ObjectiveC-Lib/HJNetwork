//
//  HJNetworkPrivate.m
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJNetworkPrivate.h"
#import <objc/message.h>
#import <objc/runtime.h>
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkUtility.h"
#endif


@implementation HJNetworkUtils

+ (BOOL)validateResumeData:(NSData *)data {
    if (!data || [data length] < 1) return NO;
    
    NSError *error;
    NSDictionary *resumeDictionary = [NSPropertyListSerialization propertyListWithData:data
                                                                               options:NSPropertyListImmutable
                                                                                format:NULL
                                                                                 error:&error];
    if (!resumeDictionary || error) return NO;
    
    // We can not actually detects if the cache file exists. This plist file has a somehow
    // complicated structue.
    // We can only assume that the plist being successfully parsed means the resume data is valid.
    return YES;
}

+ (BOOL)validateJSON:(id)json withValidator:(id)jsonValidator {
    if ([json isKindOfClass:[NSDictionary class]] && [jsonValidator isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = json;
        NSDictionary *validator = jsonValidator;
        BOOL result = YES;
        NSEnumerator *enumerator = [validator keyEnumerator];
        NSString *key;
        while ((key = [enumerator nextObject]) != nil) {
            id value = dict[key];
            id format = validator[key];
            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                result = [self validateJSON:value withValidator:format];
                if (!result) {
                    break;
                }
            } else {
                if (!object_isClass(format) || ([value isKindOfClass:format] == NO && [value isKindOfClass:[NSNull class]] == NO)) {
                    result = NO;
                    break;
                }
            }
        }
        return result;
    } else if ([json isKindOfClass:[NSArray class]] && [jsonValidator isKindOfClass:[NSArray class]]) {
        NSArray *validatorArray = (NSArray *)jsonValidator;
        if (validatorArray.count > 0) {
            NSArray *array = json;
            NSDictionary *validator = jsonValidator[0];
            for (id item in array) {
                BOOL result = [self validateJSON:item withValidator:validator];
                if (!result) {
                    return NO;
                }
            }
        }
        return YES;
    } else if (object_isClass(jsonValidator) && [json isKindOfClass:jsonValidator]) {
        return YES;
    } else {
        return NO;
    }
}

+ (BOOL)validateContentOfRequest:(HJCoreRequest *)request run:(id)run error:(NSError * _Nullable __autoreleasing *)error {
    if (run && (request.currentRun != run || request.stopped)) return NO;
    id json = [request responseJSONObject];
    id validator = [request jsonValidator];
    if (json && validator) {
        BOOL result = [self validateJSON:json withValidator:validator];
        if (!result) {
            if (error) {
                *error = [NSError errorWithDomain:HJRequestValidationErrorDomain
                                             code:HJRequestValidationErrorInvalidJSONFormat
                                         userInfo:@{NSLocalizedDescriptionKey:@"Invalid JSON format"}];
            }
            return result;
        }
    }

    /// Custom
    NSError * __autoreleasing customError = nil;
    // jsonValidator can have stopped it
    if (run && (request.currentRun != run || request.stopped)) return NO;
    BOOL result = [request customErrorValidator:&customError];
    if (result) {
        if (error) {
            if (customError) {
                *error = customError;
            } else {
                *error = [NSError errorWithDomain:HJRequestValidationErrorDomain
                                             code:HJRequestValidationErrorInvalidCustomError
                                         userInfo:@{NSLocalizedDescriptionKey:@"Invalid custom error"}];
            }
        }
        return !result;
    }

    return YES;
}

+ (NSString *)appVersionString {
    return [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"];
}

+ (NSString *)md5StringFromString:(NSString *)string {
    NSParameterAssert(string != nil && [string length] > 0);
    
    return HJNetworkMD5String(string);
}

+ (NSStringEncoding)stringEncodingWithResponse:(NSURLResponse *)response {
    NSStringEncoding stringEncoding = NSUTF8StringEncoding;
    NSString *encodingName = response.textEncodingName;
    if (encodingName) {
        CFStringEncoding encoding = CFStringConvertIANACharSetNameToEncoding((CFStringRef)encodingName);
        if (encoding != kCFStringEncodingInvalidId) {
            stringEncoding = CFStringConvertEncodingToNSStringEncoding(encoding);
        }
    }
    
    return stringEncoding;
}

@end


void HJNotifyAccessories(NSArray<id<HJRequestAccessory>> *accessories, SEL selector, id request) {
    for (id<HJRequestAccessory> accessory in accessories) {
        if ([accessory respondsToSelector:selector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(accessory, selector, request);
        }
    }
}
