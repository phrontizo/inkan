// INKRestoreHeight.m
#import "INKRestoreHeight.h"

// Monero main chain: one block a minute from the start of the chain until
// block 1009827 (the v2 hard fork, March 2016), one every two minutes since.
static const int64_t  kChainStartTime         = 1397818193;
static const int64_t  kSlowBlocksTime         = 1458748658;
static const uint64_t kSlowBlocksHeight       = 1009827;
static const int64_t  kSecondsPerBlockBefore  = 60;
static const int64_t  kSecondsPerBlockAfter   = 120;

// Taken off every converted date. The estimate runs a few days ahead of the
// real chain; starting early only costs scanning time, starting late misses funds.
static const int64_t kDateMarginSeconds = 30 * 24 * 60 * 60;

// A date is read as midnight UTC, but the user types a local date. The first
// time zone to reach a new day is UTC+14, 14 hours before UTC does. Accepting
// dates that far ahead is safe: the margin above is far larger.
static const NSTimeInterval kFurthestLocalDateAhead = 14 * 60 * 60;

uint64_t INKEstimatedBlockHeight(int64_t unixTime) {
    if (unixTime >= kSlowBlocksTime) {
        return kSlowBlocksHeight +
            (uint64_t)((unixTime - kSlowBlocksTime) / kSecondsPerBlockAfter);
    }
    if (unixTime <= kChainStartTime) return 0;
    return (uint64_t)((unixTime - kChainStartTime) / kSecondsPerBlockBefore);
}

// ASCII digits only: decimalDigitCharacterSet also holds other scripts' digits.
static BOOL INKIsDigit(unichar c) {
    return c >= '0' && c <= '9';
}

static BOOL INKIsAllDigits(NSString *text) {
    for (NSUInteger i = 0; i < text.length; i++) {
        if (!INKIsDigit([text characterAtIndex:i])) return NO;
    }
    return text.length > 0;
}

static BOOL INKHasDateForm(NSString *text) {
    if (text.length != 10) return NO;
    for (NSUInteger i = 0; i < 10; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL expectDash = (i == 4 || i == 7);
        if (expectDash ? c != '-' : !INKIsDigit(c)) return NO;
    }
    return YES;
}

/// Midnight UTC at the start of a YYYY-MM-DD date; nil if there is no such day.
static NSDate *INKDateFromText(NSString *text) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    // The literal identifier: NSGregorianCalendar is deprecated in current
    // SDKs and its replacement is not relied on being present on iOS 7.
    formatter.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:@"gregorian"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"yyyy-MM-dd";
    formatter.lenient = NO;
    NSDate *date = [formatter dateFromString:text];
    // Written back out, a real date is unchanged. Do not rely on lenient alone.
    if (!date || ![[formatter stringFromDate:date] isEqualToString:text]) return nil;
    return date;
}

static uint64_t INKHeightForDate(int64_t unixTime) {
    uint64_t estimate = INKEstimatedBlockHeight(unixTime);
    int64_t secondsPerBlock = unixTime >= kSlowBlocksTime
        ? kSecondsPerBlockAfter : kSecondsPerBlockBefore;
    uint64_t margin = (uint64_t)(kDateMarginSeconds / secondsPerBlock);
    return estimate > margin ? estimate - margin : 0;
}

INKRestoreHeightError INKParseRestoreHeight(NSString *text,
                                            uint64_t buildHeight,
                                            NSDate *now,
                                            uint64_t *height) {
    NSString *value = [text stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (value.length == 0) return INKRestoreHeightErrorBlank;

    // The chain was at buildHeight when the app was built, so an estimate below
    // it means the clock is behind the build; buildHeight is then the limit.
    uint64_t estimateNow = INKEstimatedBlockHeight((int64_t)[now timeIntervalSince1970]);
    BOOL clockBehindBuild = estimateNow < buildHeight;
    uint64_t limit = clockBehindBuild ? buildHeight : estimateNow;

    if (INKIsAllDigits(value)) {
        uint64_t result = 0;
        for (NSUInteger i = 0; i < value.length; i++) {
            uint64_t digit = (uint64_t)([value characterAtIndex:i] - '0');
            // Same test as result * 10 + digit > limit, without the overflow.
            if (digit > limit || result > (limit - digit) / 10) {
                return INKRestoreHeightErrorTooHigh;
            }
            result = result * 10 + digit;
        }
        *height = result;
        return INKRestoreHeightErrorNone;
    }

    if (!INKHasDateForm(value)) return INKRestoreHeightErrorUnrecognised;
    NSDate *date = INKDateFromText(value);
    if (!date) return INKRestoreHeightErrorNoSuchDate;

    int64_t dateTime = (int64_t)[date timeIntervalSince1970];
    BOOL startedSomewhere = [date timeIntervalSinceDate:now] <= kFurthestLocalDateAhead;
    BOOL reachedByBuild = clockBehindBuild && INKEstimatedBlockHeight(dateTime) <= limit;
    if (!startedSomewhere && !reachedByBuild) return INKRestoreHeightErrorFutureDate;

    *height = INKHeightForDate(dateTime);
    return INKRestoreHeightErrorNone;
}

NSString *INKRestoreHeightErrorMessage(INKRestoreHeightError error) {
    switch (error) {
        case INKRestoreHeightErrorNone:
            return nil;
        case INKRestoreHeightErrorBlank:
            return @"Enter the block height, or the date the wallet was created. "
                   @"If unsure, use an earlier date.";
        case INKRestoreHeightErrorUnrecognised:
            return @"Enter a block height using digits only, or a date as YYYY-MM-DD.";
        case INKRestoreHeightErrorNoSuchDate:
            return @"There is no such date. Enter a real date as YYYY-MM-DD.";
        case INKRestoreHeightErrorFutureDate:
            return @"That date is in the future. Check the date and this phone\u2019s clock.";
        case INKRestoreHeightErrorTooHigh:
            return @"That height is above the current chain. For a date, use YYYY-MM-DD.";
    }
    return nil;
}
