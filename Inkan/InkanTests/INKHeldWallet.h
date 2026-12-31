// INKHeldWallet.h — a wallet whose call into monero_c a test can hold open.
#import "INKWallet.h"

@interface INKWallet (LockTesting)
/// How many threads are waiting for another thread to leave monero_c.
+ (NSUInteger)threadsWaitingForMonero;
@end

/// What an INKWallet has open. It outlives the INKWallet, so a test can still ask
/// it whether the wallet has been closed.
@protocol INKOpenHandle
@property (nonatomic, readonly) void *walletPtr;
@end

/// A real wallet. -holdACall starts a call on a thread of its own and stops it
/// where INKWallet has everything it holds around monero_c, so a test can see
/// what the rest of the app can do meanwhile. Every wait has a time limit: a
/// deadlock fails the test instead of hanging the suite.
@interface INKHeldWallet : INKWallet

/// Run on the call's own thread, inside the call, before it is held.
@property (nonatomic, copy) void (^insideCall)(void);

/// Returns once the call is under way and held; NO if it never got there.
- (BOOL)holdACall;

/// Lets the held call go on and returns once it has finished. NO if it did not
/// finish, or if it had already gone on by itself because -letGo came too
/// late: whatever the test did in between was then blocked by the call.
- (BOOL)letGo;

@end
