//
//  HJTestConcurrency.m
//  HJNetwork
//

#import "HJTestConcurrency.h"

void HJTestConcurrently(size_t iterations, void (^block)(size_t i)) {
    static const size_t threads = 8;
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_queue_create("com.hj.test.concurrent", DISPATCH_QUEUE_CONCURRENT);
    for (size_t thread = 0; thread < threads; thread++) {
        dispatch_group_async(group, queue, ^{
            for (size_t i = thread; i < iterations; i += threads) block(i);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
}

NSUInteger HJTestLength(NSUInteger length, NSUInteger lengthForThreadSanitizer) {
#if __has_feature(thread_sanitizer)
    return lengthForThreadSanitizer;
#else
    return length;
#endif
}
