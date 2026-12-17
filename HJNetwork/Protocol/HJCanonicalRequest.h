//
//  HJCanonicalRequest.h
//  HJNetwork
//
//  Created by navy on 2022/5/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>

/*! Returns a canonical form of the supplied request.
 *  \details The Foundation URL loading system needs to be able to canonicalize URL
 *  requests for various reasons (for example, to look for cache hits).  The default
 *  HTTP/HTTPS protocol has a complex chunk of code to perform this function.  Unfortunately
 *  there's no way for third party code to access this.  Instead, we have to reimplement
 *  it all ourselves.  This is split off into a separate file to emphasise that this
 *  is standard boilerplate that you probably don't need to look at.
 *
 *  "Accept-Language" is not added: the session that sends the request does that.
 *  \param request The request to canonicalise; must not be nil.
 *  \returns The canonical request; should never be nil.
 */
extern NSMutableURLRequest * HJCanonicalRequestForRequest(NSURLRequest *request);

/// Whether the body is a stream that has to be read into memory first, so that a redirect can send it again.
extern BOOL HJShouldReadBodyOfRequest(NSURLRequest *request);

/// Reads the stream to its end. Waits as long as the stream does, so not on a thread that others need.
/// Nil if it can't be read completely, or if shouldStop, which is asked before each read, returned YES.
extern NSData * HJReadBodyStream(NSInputStream *stream, BOOL (NS_NOESCAPE ^shouldStop)(void));
