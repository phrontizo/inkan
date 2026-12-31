// Stub INKURBridge for simulator builds (bc-ur not available as arm64 simulator lib)
// Simulator only: the real INKURBridge.mm is excluded from the simulator target
// in project.yml. The device build compiles INKURBridge.mm instead.
#if TARGET_OS_SIMULATOR
#import "INKURBridge.h"

@interface INKURBridge () {
    BOOL _complete;
    NSString *_type;
    NSUInteger _totalParts;
    NSMutableSet *_receivedParts;
    NSString *_resultUR;
}
@end

@implementation INKURBridge

+ (NSArray *)splitURString:(NSString *)urString maxFragmentLength:(NSUInteger)maxLength {
    return @[urString ?: @""];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _complete = NO;
        _totalParts = 0;
        _receivedParts = [NSMutableSet set];
    }
    return self;
}

// Minimal UR parsing for test support.
// Recognises "ur:type/payload" (single-frame) and "ur:type/N-M/payload" (multi-frame).
// Like the real decoder, it keeps to the type and the number of parts it saw first.
- (BOOL)receivePart:(NSString *)urPart {
    if (!urPart || _complete) return NO;

    NSString *lower = [urPart lowercaseString];
    if (![lower hasPrefix:@"ur:"]) return NO;

    // Strip "ur:" prefix
    NSString *rest = [urPart substringFromIndex:3];

    // Find the type separator (first '/')
    NSRange firstSlash = [rest rangeOfString:@"/"];
    if (firstSlash.location == NSNotFound) return NO;

    NSString *type = [[rest substringToIndex:firstSlash.location] lowercaseString];
    if (!_type) _type = type;
    if (![type isEqualToString:_type]) return NO;

    NSString *afterType = [rest substringFromIndex:firstSlash.location + 1];

    // Check for multi-frame format: "N-M/payload"
    NSRange secondSlash = [afterType rangeOfString:@"/"];
    if (secondSlash.location != NSNotFound) {
        NSString *seqPart = [afterType substringToIndex:secondSlash.location];
        NSRange dash = [seqPart rangeOfString:@"-"];
        if (dash.location != NSNotFound) {
            NSInteger seq = [[seqPart substringToIndex:dash.location] integerValue];
            NSInteger total = [[seqPart substringFromIndex:dash.location + 1] integerValue];
            if (seq > 0 && total > 0) {
                // Multi-frame UR
                if (_totalParts != 0 && _totalParts != (NSUInteger)total) return NO;
                _totalParts = (NSUInteger)total;
                [_receivedParts addObject:@(seq)];
                if (_receivedParts.count >= _totalParts) {
                    _complete = YES;
                    _resultUR = urPart;
                }
                return YES;
            }
        }
    }

    // Single-frame UR (no sequence header): complete immediately
    _complete = YES;
    _resultUR = urPart;
    return YES;
}

- (BOOL)isComplete {
    return _complete;
}

- (NSString *)resultURString {
    return _complete ? _resultUR : nil;
}

- (float)progress {
    if (_complete) return 1.0f;
    if (_totalParts == 0) return 0.0f;
    return (float)_receivedParts.count / (float)_totalParts;
}

@end
#endif
