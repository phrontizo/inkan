// INKApplication.m
#import "INKApplication.h"
#import "INKAppDelegate.h"

@implementation INKApplication

- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) [(INKAppDelegate *)self.delegate somebodyIsThere];
    [super sendEvent:event];
}

@end
