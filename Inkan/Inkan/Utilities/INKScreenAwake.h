// INKScreenAwake.h
// Keeps the phone from locking while there is something to copy down or to scan,
// or work under way: locking closes the wallet, and the work is lost.
#import <Foundation/Foundation.h>

/// Main thread only.
@interface INKScreenAwake : NSObject

/// The screen stays on until stopFor: with the same owner, but for no more than
/// 10 minutes after the last start. Does not keep `owner` alive.
+ (void)startFor:(id)owner;
+ (void)stopFor:(id)owner;
+ (void)stopAll;

@end
