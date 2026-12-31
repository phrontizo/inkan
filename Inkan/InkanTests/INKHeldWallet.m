// INKHeldWallet.m
#import "INKHeldWallet.h"

static const int64_t kLongestHold = 20;  // seconds

@interface INKWallet (HeldWallet)
- (void)setLastSignError:(NSString *)error;
@end

@implementation INKHeldWallet {
    NSThread *_thread;
    dispatch_semaphore_t _entered;
    dispatch_semaphore_t _mayLeave;
    dispatch_semaphore_t _finished;
    BOOL _hasBeenHeld;
    BOOL _wentOnByItself;
}

static BOOL INKWaitFor(dispatch_semaphore_t semaphore, int64_t seconds) {
    return dispatch_semaphore_wait(semaphore,
        dispatch_time(DISPATCH_TIME_NOW, seconds * (int64_t)NSEC_PER_SEC)) == 0;
}

- (BOOL)holdACall {
    _entered = dispatch_semaphore_create(0);
    _mayLeave = dispatch_semaphore_create(0);
    _finished = dispatch_semaphore_create(0);
    _hasBeenHeld = NO;
    _wentOnByItself = NO;
    _thread = [[NSThread alloc] initWithTarget:self selector:@selector(makeCall) object:nil];
    _thread.stackSize = 4 * 1024 * 1024;
    [_thread start];
    return INKWaitFor(_entered, 30);
}

- (void)makeCall {
    @autoreleasepool {
        [self parseUnsignedTransactionUR:@"not a transaction"];
    }
    dispatch_semaphore_signal(_finished);
}

// -parseUnsignedTransactionUR: clears lastSignError first thing after it has
// taken the lock.
- (void)setLastSignError:(NSString *)error {
    [super setLastSignError:error];
    if ([NSThread currentThread] != _thread || _hasBeenHeld) return;
    _hasBeenHeld = YES;
    if (self.insideCall) self.insideCall();
    dispatch_semaphore_signal(_entered);
    _wentOnByItself = !INKWaitFor(_mayLeave, kLongestHold);
}

- (BOOL)letGo {
    dispatch_semaphore_signal(_mayLeave);
    return INKWaitFor(_finished, 30) && !_wentOnByItself;
}

@end
