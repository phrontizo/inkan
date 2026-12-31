// INKRestoreHeightTests.m — reading a restore height or a date.
// Expected heights were worked out separately from the block times:
// 60 s per block from 1397818193, 120 s per block from 1458748658 (block 1009827).
#import <XCTest/XCTest.h>
#import "INKRestoreHeight.h"

static const uint64_t kBuildHeight = 3700000;
static const uint64_t kUntouched = 987654321;
// 2026-12-29 12:00:00 UTC, when the chain estimate is 3841468.
static const NSTimeInterval kNow = 1798545600;
static const uint64_t kEstimateNow = 3841468;

@interface INKRestoreHeightTests : XCTestCase
@end

@implementation INKRestoreHeightTests

- (INKRestoreHeightError)parse:(NSString *)text at:(NSTimeInterval)now into:(uint64_t *)height {
    *height = kUntouched;
    return INKParseRestoreHeight(text, kBuildHeight,
                                 [NSDate dateWithTimeIntervalSince1970:now], height);
}

- (void)assertText:(NSString *)text at:(NSTimeInterval)now givesHeight:(uint64_t)expected {
    uint64_t height;
    XCTAssertEqual([self parse:text at:now into:&height], INKRestoreHeightErrorNone, @"%@", text);
    XCTAssertEqual(height, expected, @"%@", text);
}

- (void)assertText:(NSString *)text at:(NSTimeInterval)now givesError:(INKRestoreHeightError)expected {
    uint64_t height;
    XCTAssertEqual([self parse:text at:now into:&height], expected, @"%@", text);
    XCTAssertEqual(height, kUntouched, @"No height may be returned with an error: %@", text);
}

#pragma mark - Estimate

- (void)testEstimateEitherSideOfThe2016BlockTimeChange {
    XCTAssertEqual(INKEstimatedBlockHeight(1458748658), (uint64_t)1009827);
    XCTAssertEqual(INKEstimatedBlockHeight(1458748658 + 119), (uint64_t)1009827);
    XCTAssertEqual(INKEstimatedBlockHeight(1458748658 + 120), (uint64_t)1009828);
    XCTAssertEqual(INKEstimatedBlockHeight(1458748658 - 1), (uint64_t)1015507);
    XCTAssertEqual(INKEstimatedBlockHeight((int64_t)kNow), kEstimateNow);
}

- (void)testEstimateIsZeroUntilTheChainBegins {
    XCTAssertEqual(INKEstimatedBlockHeight(1397818193 + 60), (uint64_t)1);
    XCTAssertEqual(INKEstimatedBlockHeight(1397818193), (uint64_t)0);
    XCTAssertEqual(INKEstimatedBlockHeight(1397818192), (uint64_t)0);
    XCTAssertEqual(INKEstimatedBlockHeight(0), (uint64_t)0);
    XCTAssertEqual(INKEstimatedBlockHeight(INT64_MIN), (uint64_t)0);
}

#pragma mark - Heights

- (void)testBlankInput {
    [self assertText:nil at:kNow givesError:INKRestoreHeightErrorBlank];
    [self assertText:@"" at:kNow givesError:INKRestoreHeightErrorBlank];
    [self assertText:@"  \n\t " at:kNow givesError:INKRestoreHeightErrorBlank];
}

- (void)testHeightIsReturnedAsTyped {
    [self assertText:@"3123456" at:kNow givesHeight:3123456];
    [self assertText:@" 3123456\n" at:kNow givesHeight:3123456];
    [self assertText:@"0003123456" at:kNow givesHeight:3123456];
}

- (void)testExplicitZeroIsAccepted {
    [self assertText:@"0" at:kNow givesHeight:0];
    [self assertText:[@"" stringByPaddingToLength:500 withString:@"0" startingAtIndex:0]
                  at:kNow givesHeight:0];
}

- (void)testHeightLimitIsTheEstimateForNowWhenThatIsLarger {
    [self assertText:@"3841468" at:kNow givesHeight:kEstimateNow];
    [self assertText:@"3841469" at:kNow givesError:INKRestoreHeightErrorTooHigh];
    // A date typed without its dashes is not a height.
    [self assertText:@"20240115" at:kNow givesError:INKRestoreHeightErrorTooHigh];
}

- (void)testHeightLimitIsTheBuildHeightWhenTheClockIsBehindTheBuild {
    // 0 is where the phone's clock goes when its battery has died.
    for (NSNumber *clock in @[@0, @1400371200, @1735689600, @(-1e15)]) {
        [self assertText:@"3700000" at:clock.doubleValue givesHeight:kBuildHeight];
        [self assertText:@"3700001" at:clock.doubleValue givesError:INKRestoreHeightErrorTooHigh];
    }
}

- (void)testVeryLongDigitStringsDoNotOverflow {
    // 2^64 and 2^64 + 1 would wrap to 0 and 1.
    for (NSString *text in @[@"18446744073709551615", @"18446744073709551616",
                             @"18446744073709551617", @"184467440737095516150",
                             [@"" stringByPaddingToLength:5000 withString:@"9" startingAtIndex:0]]) {
        [self assertText:text at:kNow givesError:INKRestoreHeightErrorTooHigh];
    }
}

- (void)testGarbageIsNotRecognised {
    for (NSString *text in @[@"abc", @"-1", @"+5", @"12.5", @"3,700,000", @"3 700 000", @"0x10",
                             @"1e6", @"12a", @"\u0661\u0662\u0663", @"\uff11\uff12"]) {
        [self assertText:text at:kNow givesError:INKRestoreHeightErrorUnrecognised];
    }
}

#pragma mark - Dates

- (void)testDatesEitherSideOfThe2016BlockTimeChange {
    // 30 days is 43,200 one-minute blocks before the change, 21,600 two-minute blocks after.
    [self assertText:@"2016-03-23" at:kNow givesHeight:1014550 - 43200];
    [self assertText:@"2016-03-24" at:kNow givesHeight:1010068 - 21600];
}

- (void)testDateIsConvertedWithA30DayMargin {
    [self assertText:@"2020-01-01" at:kNow givesHeight:2002228 - 21600];
    [self assertText:@" 2025-01-01 " at:kNow givesHeight:3317668 - 21600];
    [self assertText:@"2024-02-29" at:kNow givesHeight:3096628 - 21600];
}

- (void)testDateNearOrBeforeTheStartOfTheChainGivesZero {
    [self assertText:@"2014-05-19" at:kNow givesHeight:790];
    [self assertText:@"2014-05-18" at:kNow givesHeight:0];
    [self assertText:@"2014-04-18" at:kNow givesHeight:0];
    [self assertText:@"2009-01-03" at:kNow givesHeight:0];
}

- (void)testImpossibleDates {
    for (NSString *text in @[@"2026-02-31", @"2025-02-29", @"2025-13-01", @"2025-00-10",
                             @"2025-01-00", @"2025-04-31", @"2025-99-99", @"0000-01-01"]) {
        [self assertText:text at:kNow givesError:INKRestoreHeightErrorNoSuchDate];
    }
}

- (void)testOtherDateFormsAreNotRecognised {
    for (NSString *text in @[@"2025-1-1", @"2025/01/01", @"01-01-2025", @"2025-01-01x", @"25-01-01",
                             @"2025-01", @"2025-01-01T00:00:00Z", @"-025-01-01", @"2025-01--1",
                             @"\u0662\u0660\u0662\u0665-01-01"]) {
        [self assertText:text at:kNow givesError:INKRestoreHeightErrorUnrecognised];
    }
}

- (void)testDatesUpTo14HoursAheadAreAccepted {
    [self assertText:@"2026-12-29" at:kNow givesHeight:3841108 - 21600];
    // 2026-12-30 begins 12 hours after kNow: it is already today east of UTC+12.
    [self assertText:@"2026-12-30" at:kNow givesHeight:3841828 - 21600];
    [self assertText:@"2026-12-31" at:kNow givesError:INKRestoreHeightErrorFutureDate];
    [self assertText:@"9999-12-31" at:kNow givesError:INKRestoreHeightErrorFutureDate];
    // 2026-12-30 begins at 1798588800; the limit is 14 hours before that.
    NSTimeInterval fourteenHoursBefore = 1798588800 - 14 * 3600;
    [self assertText:@"2026-12-30" at:fourteenHoursBefore givesHeight:3841828 - 21600];
    [self assertText:@"2026-12-30" at:fourteenHoursBefore - 1 givesError:INKRestoreHeightErrorFutureDate];
}

- (void)testTodaysLocalDateIsAcceptedInEveryTimeZoneAtEveryHour {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd";
    for (NSInteger offset = -12; offset <= 14; offset++) {
        formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:offset * 3600];
        for (NSInteger hour = 0; hour < 24; hour++) {
            NSTimeInterval now = kNow + hour * 3600;
            NSString *today = [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:now]];
            uint64_t height;
            XCTAssertEqual([self parse:today at:now into:&height], INKRestoreHeightErrorNone,
                @"%@ at UTC%+ld, hour %ld", today, (long)offset, (long)hour);
        }
    }
}

- (void)testDateLimitIsTheBuildHeightWhenTheClockIsBehindTheBuild {
    // With the clock at 1970 or 2020 every recent date looks like the future.
    // Dates the chain had reached by the build are still accepted.
    for (NSNumber *clock in @[@0, @1577836800]) {
        [self assertText:@"2025-01-01" at:clock.doubleValue givesHeight:3317668 - 21600];
        [self assertText:@"2027-01-01" at:clock.doubleValue givesError:INKRestoreHeightErrorFutureDate];
    }
}

- (void)testTodaysLocalDateIsAcceptedWithTheClockJustBehindTheBuild {
    // 2026-06-24 13:00:00 UTC, when the chain estimate is 3706138. With a
    // build height one block above that, the date that has begun at UTC+14
    // (estimate 3706468) is above the build height, but it is still today.
    uint64_t height = kUntouched;
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:1782306000];
    uint64_t buildHeight = INKEstimatedBlockHeight(1782306000) + 1;
    XCTAssertEqual(INKParseRestoreHeight(@"2026-06-25", buildHeight, now, &height),
        INKRestoreHeightErrorNone);
    XCTAssertEqual(height, INKEstimatedBlockHeight(1782345600) - 21600);
    XCTAssertEqual(INKParseRestoreHeight(@"2026-06-26", buildHeight, now, &height),
        INKRestoreHeightErrorFutureDate);
}

- (void)testDatesAreReadInUTCWhateverTheTimeZone {
    NSTimeZone *original = [NSTimeZone defaultTimeZone];
    for (NSString *name in @[@"Pacific/Kiritimati", @"Pacific/Pago_Pago"]) {
        [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:name]];
        [self assertText:@"2020-01-01" at:kNow givesHeight:2002228 - 21600];
        [self assertText:@"2026-12-31" at:kNow givesError:INKRestoreHeightErrorFutureDate];
    }
    [NSTimeZone setDefaultTimeZone:original];
}

#pragma mark - Messages

- (void)testEveryErrorHasItsOwnMessage {
    NSMutableSet *messages = [NSMutableSet set];
    for (NSInteger e = INKRestoreHeightErrorBlank; e <= INKRestoreHeightErrorTooHigh; e++) {
        NSString *message = INKRestoreHeightErrorMessage((INKRestoreHeightError)e);
        XCTAssertTrue(message.length > 0);
        [messages addObject:message ?: @""];
    }
    XCTAssertEqual(messages.count, (NSUInteger)5);
    XCTAssertNil(INKRestoreHeightErrorMessage(INKRestoreHeightErrorNone));
}

- (void)testBlankMessageSaysWhatToEnterAndToUseAnEarlierDateIfUnsure {
    NSString *message = INKRestoreHeightErrorMessage(INKRestoreHeightErrorBlank);
    for (NSString *part in @[@"height", @"date the wallet was created", @"unsure", @"earlier date"]) {
        XCTAssertTrue([message rangeOfString:part].location != NSNotFound, @"%@ not in: %@", part, message);
    }
}

@end
