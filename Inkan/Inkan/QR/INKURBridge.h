//
//  INKURBridge.h
//  Inkan
//
//  Puts the frames of an animated QR code together, with bc-ur, the C++ library
//  that monero_c uses for the same.
//

#import <Foundation/Foundation.h>

/// The most parts a code may have.
///
/// Cake Wallet's outputs are the longest codes that Inkan reads. An output takes
/// about 80 bytes, so with 130 bytes in a frame 5000 frames hold about 8000 of
/// them. That is more than anybody can scan: the screen stays on for ten minutes
/// and Inkan locks after five more, and in these 15 minutes not one of more than
/// five frames a second could be missed.
///
/// The decoder makes an entry for every part that the first frame announces, and
/// for a mixture of parts it does work that grows with the square of their number.
extern const NSUInteger INKURMaximumParts;

/// The most parts a code may have for its mixtures to be taken.
///
/// Frames numbered above the number of parts are mixtures of several parts. An
/// encoder may show them after the parts, for whoever has missed some. The
/// decoder keeps them and goes through all of them for each new frame, on the
/// main thread. Without this limit and the next one a prepared code could slow
/// the screen down until it no longer answers.
///
/// Cake Wallet shows no mixtures: monero_c gives it each part once, and it shows
/// these over and over. A longer code from another wallet that goes on with
/// mixtures instead can only be read if no part is missed.
extern const NSUInteger INKURMaximumPartsForMixtures;

/// The most different mixtures one bridge takes. A code of 50 parts seldom needs
/// more than 110 if nothing but its mixtures is seen.
extern const NSUInteger INKURMaximumMixtures;

@interface INKURBridge : NSObject

/// YES if this is a frame of a code of more than INKURMaximumParts parts.
/// receivePart: refuses it.
+ (BOOL)hasTooManyParts:(NSString *)urPart;

/// Takes the text of one QR code. NO if it is no UR, has too many parts, is a
/// mixture beyond the limits, is damaged or does not belong to the code of which
/// there are parts already.
- (BOOL)receivePart:(NSString *)urPart;
- (BOOL)isComplete;

/// The code as monero_c's functions take it: parts, joined with newlines. They
/// are not the parts that were scanned. nil if it is not complete, or if the
/// parts do not make a whole.
- (NSString *)resultURString;

/// 0.0 to 1.0
- (float)progress;

@end
