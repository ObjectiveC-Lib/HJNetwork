//
//  HJCanonicalRequest.m
//  HJNetwork
//
//  Created by navy on 2022/5/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJCanonicalRequest.h"
#import "HJCustomScheme.h"
#include <unistd.h>
#include <xlocale.h>

#pragma mark * URL canonicalization steps

/*! A step in the canonicalisation process.
 *  \details The canonicalisation process is made up of a sequence of steps, each of which is
 *  implemented by a function that matches this function pointer.  The function gets a URL
 *  and a mutable buffer holding that URL as bytes.  The function can mutate the buffer as it
 *  sees fit.  It typically does this by calling CFURLGetByteRangeForComponent to find the range
 *  of interest in the buffer.  In that case bytesInserted is the amount to adjust that range,
 *  and the function should modify that to account for any bytes it inserts or deletes.  If
 *  the function modifies the buffer too much, it can return kCFNotFound to force the system
 *  to re-create the URL from the buffer.
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
typedef CFIndex (*CanonicalRequestStepFunction)(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted);

/*! The post-scheme separate should be "://"; if that's not the case, fix it.
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
static CFIndex FixPostSchemeSeparator(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted) {
    CFRange     range;
    uint8_t *   urlDataBytes;
    NSUInteger  urlDataLength;
    NSUInteger  cursor;
    NSUInteger  separatorLength;
    NSUInteger  expectedSeparatorLength;

    range = CFURLGetByteRangeForComponent( (CFURLRef) url, kCFURLComponentScheme, NULL);
    if (range.location != kCFNotFound) {
        urlDataBytes  = [urlData mutableBytes];
        urlDataLength = [urlData length];
        
        separatorLength = 0;
        cursor = (NSUInteger) range.location + (NSUInteger) bytesInserted + (NSUInteger) range.length;
        if ((cursor < urlDataLength) && (urlDataBytes[cursor] == ':') ) {
            cursor += 1;
            separatorLength += 1;
            if ((cursor < urlDataLength) && (urlDataBytes[cursor] == '/') ) {
                cursor += 1;
                separatorLength += 1;
                if ((cursor < urlDataLength) && (urlDataBytes[cursor] == '/') ) {
                    cursor += 1;
                    separatorLength += 1;
                }
            }
        }
#pragma unused(cursor)          // quietens an analyser warning
        
        expectedSeparatorLength = strlen("://");
        if (separatorLength != expectedSeparatorLength) {
            [urlData replaceBytesInRange:NSMakeRange((NSUInteger) range.location + (NSUInteger) bytesInserted + (NSUInteger) range.length, separatorLength) withBytes:"://" length:expectedSeparatorLength];
            bytesInserted = kCFNotFound;        // have to build everything now
        }
    }
    
    return bytesInserted;
}

/*! The scheme should be lower case; if it's not, make it so.
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
static CFIndex LowercaseScheme(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted) {
    CFRange     range;
    uint8_t *   urlDataBytes;
    CFIndex     i;

    range = CFURLGetByteRangeForComponent( (CFURLRef) url, kCFURLComponentScheme, NULL);
    if (range.location != kCFNotFound) {
        urlDataBytes = [urlData mutableBytes];
        for (i = range.location + bytesInserted; i < (range.location + bytesInserted + range.length); i++) {
            urlDataBytes[i] = (uint8_t) tolower_l(urlDataBytes[i], NULL);
        }
    }
    return bytesInserted;
}

/*! The host should be lower case; if it's not, make it so.
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
static CFIndex LowercaseHost(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted) { // The host should be lower case; if it's not, make it so.
    CFRange     range;
    uint8_t *   urlDataBytes;
    CFIndex     i;

    range = CFURLGetByteRangeForComponent( (CFURLRef) url, kCFURLComponentHost, NULL);
    if (range.location != kCFNotFound) {
        urlDataBytes = [urlData mutableBytes];
        for (i = range.location + bytesInserted; i < (range.location + bytesInserted + range.length); i++) {
            urlDataBytes[i] = (uint8_t) tolower_l(urlDataBytes[i], NULL);
        }
    }
    return bytesInserted;
}

/*! An empty host should be treated as "localhost" case; if it's not, make it so.
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
static CFIndex FixEmptyHost(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted) {
    CFRange     range;
    CFRange     rangeWithSeparator;

    range = CFURLGetByteRangeForComponent( (CFURLRef) url, kCFURLComponentHost, &rangeWithSeparator);
    if (range.length == 0) {
        NSUInteger  localhostLength;

        localhostLength = strlen("localhost");
        if (range.location != kCFNotFound) {
            [urlData replaceBytesInRange:NSMakeRange( (NSUInteger) range.location + (NSUInteger) bytesInserted, 0) withBytes:"localhost" length:localhostLength];
            bytesInserted += localhostLength;
        } else if ((rangeWithSeparator.location != kCFNotFound) && (rangeWithSeparator.length == 0) ) {
            [urlData replaceBytesInRange:NSMakeRange((NSUInteger) rangeWithSeparator.location + (NSUInteger) bytesInserted, 0) withBytes:"localhost" length:localhostLength];
            bytesInserted += localhostLength;
        }
    }
    return bytesInserted;
}

/*! Transform an empty URL path to "/".  For example, "http://www.apple.com" becomes "http://www.apple.com/".
 *  \param url The original URL to work on.
 *  \param urlData The URL as a mutable buffer; the routine modifies this.
 *  \param bytesInserted The number of bytes that have been inserted so far the mutable buffer.
 *  \returns An updated value of bytesInserted or kCFNotFound if the URL must be reparsed.
 */
static CFIndex FixEmptyPath(NSURL *url, NSMutableData *urlData, CFIndex bytesInserted) {
    CFRange     range;
    CFRange     rangeWithSeparator;

    range = CFURLGetByteRangeForComponent( (CFURLRef) url, kCFURLComponentPath, &rangeWithSeparator);
    // The following is not a typo.  We use rangeWithSeparator to find where to insert the
    // "/" and the range length to decide whether we /need/ to insert the "/".
    if ((rangeWithSeparator.location != kCFNotFound) && (range.length == 0) ) {
        [urlData replaceBytesInRange:NSMakeRange( (NSUInteger) rangeWithSeparator.location + (NSUInteger) bytesInserted, 0) withBytes:"/" length:1];
        bytesInserted += 1;
    }
    return bytesInserted;
}

#pragma mark * Other request canonicalization

/*! Canonicalise the request headers.
 *  \param request The request to canonicalise.
 */
static void CanonicaliseHeaders(NSMutableURLRequest * request) {
    // If there's no content type and the request is a POST with a body, add a default
    // content type of "application/x-www-form-urlencoded".
    if (([request valueForHTTPHeaderField:@"Content-Type"] == nil) &&
        ([[request HTTPMethod] caseInsensitiveCompare:@"POST"] == NSOrderedSame) &&
        (([request HTTPBody] != nil) || ([request HTTPBodyStream] != nil)) ) {
        [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    }
    
    // If there's no "Accept" header, add a default.
    if ([request valueForHTTPHeaderField:@"Accept"] == nil) {
        [request setValue:@"*/*" forHTTPHeaderField:@"Accept"];
    }
    
    // If there's not "Accept-Encoding" header, add a default.
    if ([request valueForHTTPHeaderField:@"Accept-Encoding"] == nil) {
        [request setValue:@"gzip, deflate" forHTTPHeaderField:@"Accept-Encoding"];
    }
    
    // "Accept-Language" is left to the session that sends the request: it uses the languages of the user.
}

#pragma mark * API

extern NSMutableURLRequest * HJCanonicalRequestForRequest(NSURLRequest *request) {
    // Make a mutable copy of the request.
    NSMutableURLRequest *result = [request mutableCopy];
    
    // First up check that we're dealing with HTTP or HTTPS.  If not, do nothing (why were we we even called?).
    NSString *scheme = [[[request URL] scheme] lowercaseString];
    
    // A custom scheme can be unregistered by another thread at any time
    if ([scheme isEqual:@"http"] || [scheme isEqual:@"https"] || [HJCustomScheme containsScheme:scheme]) {
        static const CanonicalRequestStepFunction kStepFunctions[] = {
            FixPostSchemeSeparator,
            LowercaseScheme,
            LowercaseHost,
            FixEmptyHost,
            FixEmptyPath
        };
        
        NSURL *requestURL = [request URL];
        
        // Canonicalise the URL by executing each of our step functions.
        CFIndex bytesInserted = kCFNotFound;
        NSMutableData *urlData = nil;
        size_t stepIndex;
        size_t stepCount = sizeof(kStepFunctions) / sizeof(*kStepFunctions);
        for (stepIndex = 0; stepIndex < stepCount; stepIndex++) {
            // If we don't have valid URL data, create it from the URL.
            if (bytesInserted == kCFNotFound) {
                NSData *urlDataImmutable = CFBridgingRelease( CFURLCreateData(NULL, (CFURLRef) requestURL, kCFStringEncodingUTF8, true) );
                
                if (!urlDataImmutable) return result;
                urlData = [urlDataImmutable mutableCopy];
                
                bytesInserted = 0;
            }
            
            // Run the step.
            bytesInserted = kStepFunctions[stepIndex](requestURL, urlData, bytesInserted);
            
            // If the step invalidated our URL (or we're on the last step, whereupon we'll need
            // the URL outside of the loop), recreate the URL from the URL data.
            if ((bytesInserted == kCFNotFound) || ((stepIndex + 1) == stepCount) ) {
                requestURL = CFBridgingRelease( CFURLCreateWithBytes(NULL, [urlData bytes], (CFIndex) [urlData length], kCFStringEncodingUTF8, NULL) );
                
                // Not every URL can be repaired, the system decides what to do with it
                if (!requestURL) return result;
                urlData = nil;
            }
        }
        
        [result setURL:requestURL];
        
        // Canonicalise the headers.
        CanonicaliseHeaders(result);
    }
    
    return result;
}

/// Bodies up to this size are read into memory, larger ones are only streamed
static const long long HJBufferedBodyLimit = 10 * 1024 * 1024;

/// A stream can be sent only once, so a redirect that repeats the body needs the data. Not if the length is known and large:
/// an upload of a large file must not end up in memory. If it is unknown, only the body of a POST is read.
extern BOOL HJShouldReadBodyOfRequest(NSURLRequest *request) {
    if (request.HTTPBody || !request.HTTPBodyStream) return NO;
    long long length = [request valueForHTTPHeaderField:@"Content-Length"].longLongValue;
    if (length > HJBufferedBodyLimit) return NO;
    return length > 0 || [request.HTTPMethod isEqualToString:@"POST"];
}

/// Whether a read would wait for data. Only the streams of the system are asked: those of an app can also say NO at their
/// end, which only another read finds.
static BOOL HJStreamWaitsForData(NSInputStream *stream) {
    static Class systemClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ systemClass = [[NSInputStream inputStreamWithData:NSData.data] class]; });
    if (![stream isKindOfClass:systemClass] || stream.streamStatus != NSStreamStatusOpen || stream.hasBytesAvailable) return NO;
    // A stream of empty data says NO as well. This lets it find out that it is at its end.
    uint8_t *bytes = NULL;
    NSUInteger length = 0;
    [stream getBuffer:&bytes length:&length];
    return stream.streamStatus == NSStreamStatusOpen && !stream.hasBytesAvailable;
}

extern NSData * HJReadBodyStream(NSInputStream *stream, BOOL (NS_NOESCAPE ^shouldStop)(void), void (NS_NOESCAPE ^didRead)(void)) {
    uint8_t buffer[16 * 1024];
    NSMutableData *data = [NSMutableData data];
    const useconds_t shortestPause = 500, longestPause = 50 * 1000;
    useconds_t pause = shortestPause;
    BOOL complete = NO;
    [stream open];
    while (!shouldStop()) {
        // A read that waits for data can't be interrupted
        if (HJStreamWaitsForData(stream)) {
            usleep(pause);
            pause = MIN(pause * 2, longestPause);
            continue;
        }
        pause = shortestPause;
        NSInteger count = [stream read:buffer maxLength:sizeof(buffer)];
        if (count <= 0) {
            complete = count == 0 && !shouldStop();
            break;
        }
        if ((long long)data.length + (long long)count > HJBufferedBodyLimit) break;
        [data appendBytes:buffer length:(NSUInteger)count];
        if (didRead) didRead();
    }
    [stream close];
    return complete ? data : nil;
}
