//
//  INKURFrames.h — the frames of an animated QR code, as Cake Wallet shows them.
//
//  Made with the encoder of bc-ur, the library whose decoder INKURBridge uses.
//  Only tests use this.
//

#import <Foundation/Foundation.h>

@interface INKURFrames : NSObject

/// `length` bytes that look like nothing in particular, and always the same.
+ (NSData *)bytes:(NSUInteger)length;

/// A code of one part with these contents.
+ (NSString *)codeOfType:(NSString *)type contents:(NSData *)contents;

/// The first `count` frames of the contents in parts of at most `length` bytes,
/// or as many as there are parts if `count` is 0. Every frame after those is a
/// mixture of several parts.
+ (NSArray *)framesOfType:(NSString *)type contents:(NSData *)contents
                   length:(NSUInteger)length count:(NSUInteger)count;

/// The first `count` mixtures that leave out the first part, so that they never
/// make a whole.
+ (NSArray *)mixturesWithoutTheFirstPartOfType:(NSString *)type contents:(NSData *)contents
                                        length:(NSUInteger)length count:(NSUInteger)count;

/// The contents of a code: one part, or parts joined with newlines. nil if they
/// do not make a whole.
+ (NSData *)contentsOf:(NSString *)code;

/// The parts of `code`, a code of one part, in fragments of at most `length` bytes.
+ (NSArray *)framesOf:(NSString *)code length:(NSUInteger)length;

/// The parts of contents whose checksum is not the one that they announce.
+ (NSArray *)framesWithAWrongChecksumOfType:(NSString *)type contents:(NSData *)contents length:(NSUInteger)length;

@end
