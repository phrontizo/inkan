// INKScreenAwake.m
#import "INKScreenAwake.h"
#import <UIKit/UIKit.h>

static const NSTimeInterval kLongest = 10.0 * 60.0;

static NSHashTable *sOwners, *sReaders;
static NSTimer *sTimer;

@implementation INKScreenAwake

+ (void)initialize {
    if (sOwners) return;
    sOwners = [NSHashTable weakObjectsHashTable];
    sReaders = [NSHashTable weakObjectsHashTable];
}

+ (void)startFor:(id)owner {
    [sOwners addObject:owner];
    [self start];
}

+ (void)startReadingFor:(id)owner {
    [sReaders addObject:owner];
    [self start];
}

+ (void)start {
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
    [self stopIfNobodyIsLeft];
}

+ (void)stopReadingFor:(id)owner {
    [sReaders removeObject:owner];
    [self stopIfNobodyIsLeft];
}

+ (void)stopIfNobodyIsLeft {
    // count may include owners that are gone
    if (sOwners.allObjects.count == 0 && sReaders.allObjects.count == 0) [self stopAll];
}

+ (void)stopAll {
    [sOwners removeAllObjects];
    [sReaders removeAllObjects];
    [sTimer invalidate];
    sTimer = nil;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
}

+ (BOOL)isAwake {
    return sOwners.allObjects.count > 0;
}

+ (NSTimer *)timer {
    return sTimer;
}

@end
