//
//  HJTestConcurrency.h
//  HJNetwork
//

#import <Foundation/Foundation.h>

/// Like dispatch_apply on 8 threads, but without the false reports dispatch_apply gives with the Thread Sanitizer.
FOUNDATION_EXPORT void HJTestConcurrently(size_t iterations, void (^_Nonnull block)(size_t i));
