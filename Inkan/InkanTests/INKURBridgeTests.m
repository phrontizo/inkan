// INKURBridgeTests.m — putting the frames of an animated QR code together.
// The frames come from the encoder of bc-ur, the library behind the bridge.
#import <XCTest/XCTest.h>
#import "INKURBridge.h"
#import "INKURFrames.h"

static NSString *const kType = @"xmr-output";

@interface INKURBridgeTests : XCTestCase
@end

@implementation INKURBridgeTests

/// A bridge that has been given these frames, whatever it said to them.
- (INKURBridge *)bridgeAfter:(NSArray *)frames {
    INKURBridge *bridge = [[INKURBridge alloc] init];
    for (NSString *frame in frames) [bridge receivePart:frame];
    return bridge;
}

- (void)assert:(INKURBridge *)bridge holds:(NSData *)contents type:(NSString *)type {
    XCTAssertTrue([bridge isComplete]);
    XCTAssertEqual([bridge progress], 1.0f);
    NSString *result = [bridge resultURString];
    NSString *start = [NSString stringWithFormat:@"ur:%@/", type];
    XCTAssertTrue([result hasPrefix:start], @"%.60s", result.UTF8String);
    XCTAssertEqualObjects([INKURFrames contentsOf:result], contents);
}

#pragma mark - Putting a code together

- (void)testACodeOfOnePart {
    NSData *contents = [INKURFrames bytes:90];
    INKURBridge *bridge = [[INKURBridge alloc] init];
    XCTAssertFalse([bridge isComplete]);
    XCTAssertNil([bridge resultURString]);
    XCTAssertEqual([bridge progress], 0.0f);
    XCTAssertTrue([bridge receivePart:[INKURFrames codeOfType:kType contents:contents]]);
    [self assert:bridge holds:contents type:kType];
}

- (void)testACodeOfSeveralPartsInAnyOrder {
    NSData *contents = [INKURFrames bytes:1234];
    NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:130 count:0];
    XCTAssertEqual(frames.count, (NSUInteger)10);
    for (NSArray *order in @[frames, [[frames reverseObjectEnumerator] allObjects]]) {
        INKURBridge *bridge = [[INKURBridge alloc] init];
        float before = 0.0f;
        for (NSString *frame in order) {
            XCTAssertFalse([bridge isComplete]);
            XCTAssertNil([bridge resultURString]);
            XCTAssertTrue([bridge receivePart:frame]);
            XCTAssertGreaterThan([bridge progress], before);
            before = [bridge progress];
        }
        [self assert:bridge holds:contents type:kType];
        XCTAssertFalse([bridge receivePart:frames[0]], @"A complete code takes nothing more");
    }
}

// QR codes of capital letters are smaller, so a wallet may use them.
- (void)testCapitalLetters {
    NSData *contents = [INKURFrames bytes:400];
    NSMutableArray *frames = [NSMutableArray array];
    for (NSString *frame in [INKURFrames framesOfType:kType contents:contents length:130 count:0]) {
        [frames addObject:[frame uppercaseString]];
    }
    [self assert:[self bridgeAfter:frames] holds:contents type:kType];
}

- (void)testLostAndRepeatedFrames {
    NSData *contents = [INKURFrames bytes:1300];
    // Ten parts, then mixtures of several
    NSArray *all = [INKURFrames framesOfType:kType contents:contents length:130 count:60];
    INKURBridge *bridge = [[INKURBridge alloc] init];
    NSUInteger taken = 0;
    for (NSUInteger i = 0; i < all.count && ![bridge isComplete]; i++) {
        if (i == 1 || i == 4 || i == 8 || i == 12) continue; // lost
        XCTAssertTrue([bridge receivePart:all[i]]);
        if (![bridge isComplete]) XCTAssertTrue([bridge receivePart:all[i]], @"Seen twice");
        taken++;
    }
    XCTAssertGreaterThanOrEqual(taken, (NSUInteger)10);
    [self assert:bridge holds:contents type:kType];

    // Without the mixtures the lost parts are missing.
    NSMutableArray *some = [[all subarrayWithRange:NSMakeRange(0, 10)] mutableCopy];
    [some removeObjectAtIndex:4];
    bridge = [self bridgeAfter:[some arrayByAddingObjectsFromArray:some]];
    XCTAssertFalse([bridge isComplete]);
    XCTAssertNil([bridge resultURString]);
}

#pragma mark - What does not belong

- (void)testFramesOfAnotherCodeAreRefused {
    NSData *contents = [INKURFrames bytes:500];
    NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:130 count:0];
    NSMutableData *altered = [contents mutableCopy];
    ((uint8_t *)altered.mutableBytes)[499] ^= 1;
    NSDictionary *others = @{
        @"another type": [INKURFrames framesOfType:@"xmr-txunsigned" contents:contents length:130 count:0],
        @"other contents": [INKURFrames framesOfType:kType contents:altered length:130 count:0],
        @"another number of parts": [INKURFrames framesOfType:kType contents:contents length:100 count:0],
        @"another length": [INKURFrames framesOfType:kType contents:[INKURFrames bytes:501] length:130 count:0],
    };
    for (NSString *what in others) {
        INKURBridge *bridge = [[INKURBridge alloc] init];
        for (NSUInteger i = 0; i < frames.count; i++) {
            XCTAssertTrue([bridge receivePart:frames[i]]);
            XCTAssertFalse([bridge receivePart:others[what][i]], @"%@", what);
        }
        [self assert:bridge holds:contents type:kType];
    }
}

- (void)testAFrameThatWasMisreadIsRefused {
    NSData *contents = [INKURFrames bytes:300];
    NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:130 count:0];
    XCTAssertEqual(frames.count, (NSUInteger)3);
    NSString *frame = frames[1];
    INKURBridge *bridge = [self bridgeAfter:@[frames[0]]];
    // "ae" and "ad" both stand for a byte, so only the checksum tells.
    NSRange ae = [frame rangeOfString:@"ae" options:NSBackwardsSearch];
    NSString *misread = ae.length ? [frame stringByReplacingCharactersInRange:ae withString:@"ad"] : nil;
    for (NSString *bad in @[misread ?: @"", [frame substringToIndex:frame.length - 2],
                            [frame stringByAppendingString:@"ae"],
                            [frame stringByReplacingOccurrencesOfString:@"/2-3/" withString:@"/3-3/"],
                            [frame stringByReplacingOccurrencesOfString:@"/2-3/" withString:@"/2-4/"]]) {
        XCTAssertNotEqualObjects(bad, frame);
        XCTAssertFalse([bridge receivePart:bad], @"%@", bad);
    }
    XCTAssertFalse([bridge isComplete]);
    [bridge receivePart:frame];
    [bridge receivePart:frames[2]];
    [self assert:bridge holds:contents type:kType];
}

- (void)testAWholeWithTheWrongChecksumHasNoResult {
    NSArray *frames = [INKURFrames framesWithAWrongChecksumOfType:kType contents:[INKURFrames bytes:300] length:130];
    INKURBridge *bridge = [self bridgeAfter:frames];
    XCTAssertTrue([bridge isComplete]);
    XCTAssertNil([bridge resultURString]);
}

- (void)testTextThatIsNoCodeIsRefused {
    INKURBridge *bridge = [[INKURBridge alloc] init];
    NSString *whole = [INKURFrames codeOfType:kType contents:[INKURFrames bytes:20]];
    unichar half = 0xD800; // half of a pair, which UTF-8 has no form for
    for (NSString *text in @[@"", @"ur:", @"ur:xmr-output", @"ur:xmr-output/", @"https://example.com/a/b",
                             @"ur:xmr-output/zz", @"ur:xmr output/aeadaolazmjendeoti",
                             [whole stringByReplacingOccurrencesOfString:@"ur:" withString:@"re:"],
                             [NSString stringWithCharacters:&half length:1]]) {
        XCTAssertFalse([bridge receivePart:text], @"%@", text);
    }
    XCTAssertFalse([bridge receivePart:nil]);
    XCTAssertFalse([bridge isComplete]);
    XCTAssertEqual([bridge progress], 0.0f);
    XCTAssertTrue([bridge receivePart:whole], @"None of them has spoilt it");
}

#pragma mark - What the bridge refuses before the decoder sees it

/// The start of a frame, up to the numbers, and what follows them.
- (void)split:(NSString *)frame into:(NSString **)start and:(NSString **)end {
    NSArray *parts = [frame componentsSeparatedByString:@"/"];
    XCTAssertEqual(parts.count, (NSUInteger)3);
    *start = [parts[0] stringByAppendingString:@"/"];
    *end = [@"/" stringByAppendingString:parts[2]];
}

// The decoder makes an entry for each part that the first frame announces.
- (void)testACodeOfTooManyPartsIsRefused {
    XCTAssertEqual(INKURMaximumParts, (NSUInteger)5000);
    // The shortest parts that the encoder makes have ten bytes.
    NSArray *most = [INKURFrames framesOfType:kType contents:[INKURFrames bytes:50000] length:10 count:5001];
    NSArray *more = [INKURFrames framesOfType:kType contents:[INKURFrames bytes:50010] length:10 count:5002];
    XCTAssertTrue([most[0] hasPrefix:@"ur:xmr-output/1-5000/"]);
    XCTAssertTrue([more[0] hasPrefix:@"ur:xmr-output/1-5001/"]);
    for (NSString *frame in @[more[0], more[4999], more[5000], more[5001], [more[0] uppercaseString]]) {
        INKURBridge *bridge = [[INKURBridge alloc] init];
        XCTAssertTrue([INKURBridge hasTooManyParts:frame], @"%@", frame);
        XCTAssertFalse([bridge receivePart:frame], @"%@", frame);
        // Nothing of it has been kept
        [bridge receivePart:most[0]];
        XCTAssertGreaterThan([bridge progress], 0.0f);
    }
    XCTAssertFalse([INKURBridge hasTooManyParts:most[5000]], @"A mixture, which is refused for another reason");
    for (NSString *frame in @[most[0], most[4999]]) {
        XCTAssertFalse([INKURBridge hasTooManyParts:frame], @"%@", frame);
        XCTAssertTrue([[[INKURBridge alloc] init] receivePart:frame], @"%@", frame);
    }
    [self assert:[self bridgeAfter:[most subarrayWithRange:NSMakeRange(0, 5000)]]
           holds:[INKURFrames bytes:50000] type:kType];
}

// The decoder keeps every mixture and goes through all of them for each frame.
- (void)testMixturesAreTakenOnlyOfShortCodes {
    XCTAssertEqual(INKURMaximumPartsForMixtures, (NSUInteger)50);
    for (NSNumber *parts in @[@50, @51]) {
        NSUInteger count = parts.unsignedIntegerValue;
        NSData *contents = [INKURFrames bytes:count * 100];
        NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:100 count:count + 20];
        INKURBridge *bridge = [self bridgeAfter:@[frames[0]]];
        for (NSUInteger i = count; i < frames.count; i++) {
            float before = [bridge progress];
            XCTAssertEqual([bridge receivePart:frames[i]], count == 50, @"%@", frames[i]);
            XCTAssertEqual([bridge progress] > before, count == 50);
            XCTAssertFalse([INKURBridge hasTooManyParts:frames[i]]);
            // Nor is it the start of a code
            XCTAssertEqual([[[INKURBridge alloc] init] receivePart:frames[i]], count == 50);
        }
        for (NSUInteger i = 1; i < count && ![bridge isComplete]; i++) XCTAssertTrue([bridge receivePart:frames[i]]);
        [self assert:bridge holds:contents type:kType];
    }
}

- (void)testABridgeTakesALimitedNumberOfMixtures {
    XCTAssertEqual(INKURMaximumMixtures, (NSUInteger)150);
    NSData *contents = [INKURFrames bytes:5000];
    NSArray *mixtures = [INKURFrames mixturesWithoutTheFirstPartOfType:kType contents:contents length:100 count:152];
    NSArray *others = [INKURFrames framesOfType:@"xmr-txunsigned" contents:contents length:100 count:60];
    INKURBridge *bridge = [[INKURBridge alloc] init];
    for (NSUInteger i = 0; i < 150; i++) {
        XCTAssertTrue([bridge receivePart:mixtures[i]], @"%lu", (unsigned long)i);
        // Neither one seen twice nor one of another code counts.
        XCTAssertTrue([bridge receivePart:mixtures[i]], @"%lu", (unsigned long)i);
        XCTAssertFalse([bridge receivePart:others[50 + i % 10]]);
    }
    XCTAssertFalse([bridge receivePart:mixtures[150]]);
    XCTAssertFalse([bridge receivePart:mixtures[151]]);
    XCTAssertTrue([bridge receivePart:mixtures[149]], @"One that it has already");
    XCTAssertFalse([bridge isComplete]);
    // Parts are still taken.
    NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:100 count:0];
    for (NSString *frame in frames) if (![bridge isComplete]) XCTAssertTrue([bridge receivePart:frame]);
    [self assert:bridge holds:contents type:kType];
}

// Whoever starts scanning late sees nothing but mixtures.
- (void)testTheLongestCodeWithMixturesIsReadFromThemAlone {
    for (NSUInteger extra = 0; extra < 10; extra++) {
        NSData *contents = [INKURFrames bytes:5000 - extra];
        NSArray *frames = [INKURFrames framesOfType:kType contents:contents length:100 count:200];
        INKURBridge *bridge = [self bridgeAfter:[frames subarrayWithRange:NSMakeRange(50, 150)]];
        [self assert:bridge holds:contents type:kType];
    }
}

// The decoder reads the numbers with a function that also accepts spaces, signs
// and whatever follows them, and it skips empty parts of the path.
- (void)testTheNumbersOfAFrameMustHaveTheirPlainForm {
    NSString *frame = [INKURFrames framesOfType:kType contents:[INKURFrames bytes:300] length:130 count:0][1];
    NSString *start = nil, *end = nil;
    [self split:frame into:&start and:&end];
    for (NSString *numbers in @[@" 2-3", @"2 -3", @"2- 3", @"2-3 ", @"+2-3", @"2-+3", @"2--3", @"-2-3", @"2-3-", @"2-3-1",
                                @"2-3x", @"2x-3", @"02-3", @"2-03", @"0x2-3", @"2-3.0", @"2-3e0", @"2_3", @"2", @"2-", @"-3",
                                @"/2-3", @"2-3/", @"\t2-3", @"2-3\n", @"\u0662-3", @"4294967298-3", @"0-3", @"2-0", @""]) {
        INKURBridge *bridge = [[INKURBridge alloc] init];
        NSString *bad = [NSString stringWithFormat:@"%@%@%@", start, numbers, end];
        XCTAssertFalse([bridge receivePart:bad], @"'%@'", numbers);
        XCTAssertEqual([bridge progress], 0.0f, @"'%@'", numbers);
        XCTAssertFalse([INKURBridge hasTooManyParts:bad], @"'%@'", numbers);
    }
    for (NSString *bad in @[[@"ur:/" stringByAppendingString:[frame substringFromIndex:3]],
                            [frame stringByAppendingString:@"/"], [frame stringByAppendingString:@"/ae"]]) {
        XCTAssertFalse([[[INKURBridge alloc] init] receivePart:bad], @"%@", bad);
        XCTAssertFalse([INKURBridge hasTooManyParts:bad], @"%@", bad);
    }
    NSString *plain = [NSString stringWithFormat:@"%@2-3%@", start, end];
    XCTAssertTrue([[[INKURBridge alloc] init] receivePart:plain]);
}

- (void)testOnlyAFrameWithNumbersCanHaveTooManyParts {
    NSString *whole = [INKURFrames codeOfType:kType contents:[INKURFrames bytes:20]];
    for (NSString *text in @[@"", @"ur:", @"5001", @"1-5001", @"https://example.com/1-5001/ae", whole]) {
        XCTAssertFalse([INKURBridge hasTooManyParts:text], @"%@", text);
    }
    XCTAssertFalse([INKURBridge hasTooManyParts:nil]);
}

#pragma mark - The result

// monero_c takes a code as lines, one for each part. A single long part takes it
// a time that grows with the square of the length.
- (void)testTheResultIsInLinesOfLimitedLength {
    NSDictionary *lines = @{@1: @1, @9: @1, @10: @1, @11: @1, @999: @1, @1000: @1, @1001: @2, @2000: @2, @2001: @3, @50000: @50};
    for (NSNumber *length in lines) {
        NSData *contents = [INKURFrames bytes:length.unsignedIntegerValue];
        // Contents of less than ten bytes come in one part.
        NSArray *frames = length.intValue <= 130 ? @[[INKURFrames codeOfType:kType contents:contents]]
            : [INKURFrames framesOfType:kType contents:contents length:130 count:0];
        INKURBridge *bridge = [self bridgeAfter:frames];
        [self assert:bridge holds:contents type:kType];
        NSArray *result = [[bridge resultURString] componentsSeparatedByString:@"\n"];
        XCTAssertEqual(result.count, [lines[length] unsignedIntegerValue], @"%@ bytes", length);
        for (NSString *line in result) {
            XCTAssertTrue([line hasPrefix:@"ur:xmr-output/"]);
            XCTAssertLessThan(line.length, (NSUInteger)2100, @"%@ bytes", length);
        }
        XCTAssertEqualObjects([bridge resultURString], [result componentsJoinedByString:@"\n"], @"The same each time");
    }
}

@end
