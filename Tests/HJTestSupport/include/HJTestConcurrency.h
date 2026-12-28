//
//  HJTestConcurrency.h
//  HJNetwork
//

#import <Foundation/Foundation.h>

/// Like dispatch_apply on 8 threads, but without the false reports dispatch_apply gives with the Thread Sanitizer.
/// dispatch_apply copies a block from the stack after the point the sanitizer takes as the start of the other threads, so their
/// first read of what the block captured looks like a race with that copy. dispatch_group_async copies it before.
FOUNDATION_EXPORT void HJTestConcurrently(size_t iterations, void (^_Nonnull block)(size_t i));

/// The length of the data for a test: `length`, or `lengthForThreadSanitizer` if the tests run with the Thread Sanitizer.
/// Its runtime can crash in MetaMap::AllocBlock while memory of more than 128 KiB is allocated or released and other threads
/// allocate, see .github/check-tsan-crash.sh. Buffers grow in steps, so stay well below that. Not for a test that needs the size.
FOUNDATION_EXPORT NSUInteger HJTestLength(NSUInteger length, NSUInteger lengthForThreadSanitizer);
