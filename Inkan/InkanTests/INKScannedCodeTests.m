// INKScannedCodeTests.m — a code on its way from the camera to monero_c: the
// scanner puts the frames together, and the wallet reads what comes out.
#import <XCTest/XCTest.h>
#import "INKWallet.h"
#import "INKQRScannerController.h"
#import "INKURBridge.h"
#import "INKURFrames.h"
#import "INKOutputFixtures.h"
#import "INKUnsignedTxFixtures.h"

@interface INKScannedCodeTests : XCTestCase <INKQRScannerDelegate>
@property (nonatomic, copy) NSString *payload;
@end

@implementation INKScannedCodeTests

- (void)scannerDidDetectQRCode:(NSString *)content { (void)content; }
- (void)scannerDidCompleteURPayload:(NSString *)fullPayload { self.payload = fullPayload; }
- (void)scannerDidUpdateProgress:(float)progress { (void)progress; }
- (void)scannerDidRefuseTooManyParts {}

/// What the scanner hands on once it has seen the frames of `code`.
- (NSString *)scanned:(NSString *)code {
    INKQRScannerController *scanner = [[INKQRScannerController alloc] init];
    scanner.delegate = self;
    [scanner startScanning];
    self.payload = nil;
    for (NSString *frame in [INKURFrames framesOf:code length:130]) [scanner processQRContent:frame];
    XCTAssertEqualObjects([INKURFrames contentsOf:self.payload], [INKURFrames contentsOf:code]);
    return self.payload;
}

/// The forms in which `code` may reach a wallet: as it was scanned, and in lines
/// so short that even the smallest code has several.
- (NSArray *)formsOf:(NSString *)code {
    NSString *lines = [[INKURFrames framesOf:code length:50] componentsJoinedByString:@"\n"];
    XCTAssertTrue([lines rangeOfString:@"\n"].length > 0);
    return @[[self scanned:code], lines];
}

- (INKWallet *)wallet {
    INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:kINKFixtureSeed password:@""];
    XCTAssertNotNil(wallet);
    return wallet;
}

/// Whether a fresh wallet imports these outputs, and what it says or exports then.
- (NSArray *)importOf:(NSString *)outputs {
    INKWallet *wallet = [self wallet];
    BOOL imported = [wallet importOutputsUR:outputs];
    // The exported code is encrypted with random numbers: compare the lengths.
    NSArray *result = imported ? @[@YES, @([INKURFrames contentsOf:[wallet exportOutputsUR:100000]].length),
                                         @([INKURFrames contentsOf:[wallet exportKeyImagesUR:100000]].length)]
                               : @[@NO, [wallet lastError] ?: @""];
    [wallet close];
    return result;
}

- (void)testOutputsAreAcceptedAsTheyWereScanned {
    NSDictionary *codes = @{
        @"no outputs": kINKNoOutputsUR,
        @"one output": kINKOutput3_7UR,
        @"three outputs": kINKGoodOutputsUR,
        @"three outputs, older format": kINKGoodOutputsOldFormatUR,
        @"an output in each account": kINKEveryAccountUsedUR,
        @"outputs with many subaddresses, older format": kINK40000SubaddressesOldFormatUR,
    };
    for (NSString *what in codes) {
        NSArray *expected = [self importOf:codes[what]];
        XCTAssertEqualObjects(expected[0], @YES, @"%@: %@", what, expected[1]);
        for (NSString *form in [self formsOf:codes[what]]) {
            XCTAssertEqualObjects([self importOf:form], expected, @"%@", what);
        }
    }
    XCTAssertTrue([[self scanned:kINKEveryAccountUsedUR] rangeOfString:@"\n"].length > 0, @"One of them is long");
}

- (void)testRefusedOutputsAreRefusedForTheSameReason {
    for (NSString *code in @[kINKBadLastUR, kINKUnknownFormatUR, kINK40001SubaddressesOldFormatUR,
                             kINK1000001PlaceholdersUR]) {
        NSArray *expected = [self importOf:code];
        XCTAssertEqualObjects(expected[0], @NO);
        for (NSString *form in [self formsOf:code]) XCTAssertEqualObjects([self importOf:form], expected);
    }
}

- (void)testTransactionsAreShownAndSignedAsTheyWereScanned {
    INKWallet *wallet = [self wallet];
    NSDictionary *codes = @{
        @"without a payment ID": kINKNoIdTxUR,
        @"with a short payment ID": kINKShortIdTxUR,
        @"with a long payment ID": kINKLongIdTxUR,
        @"with its output": kINKSignableTxUR,
    };
    for (NSString *what in codes) {
        NSDictionary *expected = [wallet parseUnsignedTransactionUR:codes[what]];
        XCTAssertNotNil(expected, @"%@: %@", what, wallet.lastSignError);
        for (NSString *form in [self formsOf:codes[what]]) {
            NSDictionary *shown = [wallet parseUnsignedTransactionUR:form];
            XCTAssertEqualObjects(shown, expected, @"%@", what);
            NSString *signedUR = [wallet signLoadedUnsignedTransactionShownAs:shown];
            XCTAssertTrue([signedUR rangeOfString:@"ur:xmr-txsigned/"].length > 0, @"%@: %@", what, wallet.lastSignError);
        }
    }
    // The smallest there is: it holds no transaction at all.
    for (NSString *form in [self formsOf:kINKNoTxUR]) {
        XCTAssertNil([wallet parseUnsignedTransactionUR:form]);
        XCTAssertEqualObjects(wallet.lastSignError, @"Empty transaction QR");
    }
    [wallet close];
}

// The outputs of a wallet that has thousands: made up here, so monero_c refuses
// the contents, but only after it has put the lines together.
- (void)testALongCodeIsReadToItsEnd {
    NSMutableData *contents = [NSMutableData dataWithBytes:(uint8_t[]){0x5a, 0x00, 0x01, 0xd4, 0xc0} length:5];
    [contents appendData:[INKURFrames bytes:120000]]; // CBOR: a string of 120,000 bytes
    NSString *code = [INKURFrames codeOfType:@"xmr-output" contents:contents];
    NSString *scanned = [self scanned:code];
    INKWallet *wallet = [self wallet];
    NSDate *start = [NSDate date];
    XCTAssertFalse([wallet importOutputsUR:scanned]);
    NSTimeInterval lines = -start.timeIntervalSinceNow;
    NSString *error = [wallet lastError];
    XCTAssertTrue([error rangeOfString:@"didn't complete"].length == 0, @"%@", error);
    start = [NSDate date];
    XCTAssertFalse([wallet importOutputsUR:code]);
    XCTAssertEqualObjects([wallet lastError], error);
    XCTAssertLessThan(lines * 3, -start.timeIntervalSinceNow, @"One long part takes many times as long");
    [wallet close];
}

@end
