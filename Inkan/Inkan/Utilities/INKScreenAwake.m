// INKScreenAwake.m
#import "INKScreenAwake.h"
#import <UIKit/UIKit.h>

static const NSTimeInterval kLongest = 10.0 * 60.0;

static NSHashTable *sOwners;
static NSTimer *sTimer;

@implementation INKScreenAwake

+ (void)startFor:(id)owner {
    if (!sOwners) sOwners = [NSHashTable weakObjectsHashTable];
    [sOwners addObject:owner];
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [sTimer invalidate];
    sTimer = [NSTimer scheduledTimerWithTimeInterval:kLongest
                                              target:self
                                            selector:@selector(stopAll)
                                            userInfo:nil
                                             repeats:NO];
}

+ (void)stopFor:(id)owner {
    [sOwners removeObject:owner];
    // count may include owners that are gone
    if (sOwners.allObjects.count == 0) [self stopAll];
}

+ (void)stopAll {
    [sOwners removeAllObjects];
    [sTimer invalidate];
    sTimer = nil;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
}

+ (NSTimer *)timer {
    return sTimer;
}

@end
