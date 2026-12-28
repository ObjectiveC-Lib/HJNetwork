//
//  HJUploadInputStream.h
//  HJNetwork
//
//  Created by navy on 2022/9/7.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class HJUploadFileFragment;

/// 边读边发送一个分片，cryptoEnable 时边读边加密，数据不会全部放进内存。
/// 长度是分片的 size，加密时是 cryptoSize。关闭后可以重新打开，从头开始读。
/// 请求要重新发送时（例如 307 重定向或登录后），会复制它再从头开始读。
/// 读完并关闭后，分片的 MD5（加密时是 cryptoMD5）就有了。
/// 本流按轮询方式消费（open / hasBytesAvailable / read:maxLength: / close），不通过 RunLoop 派发 NSStreamDelegate 事件。
@interface HJUploadInputStream : NSInputStream <NSCopying>

- (instancetype)initWithFragment:(nullable HJUploadFileFragment *)fragment;

@end

NS_ASSUME_NONNULL_END
