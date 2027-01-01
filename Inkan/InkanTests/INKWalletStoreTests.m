#import <XCTest/XCTest.h>
#include <sys/stat.h>
#import <CommonCrypto/CommonCrypto.h>
#import <objc/runtime.h>
#import "INKWalletStore.h"
#import "INKSecureStorage.h"
#import "INKOldFormat.h"
#import "INKBruteForceGuard.h"

// Swizzle helper: capture the NSMutableData returned by decryptRecord:as:masterKey:
// so tests can verify it was zeroed after use.
static NSMutableData *s_capturedDecryptedData = nil;
static IMP s_originalDecryptDataIMP = NULL;

// Swizzle helper: capture file contents just before NSFileManager removeItemAtPath:error:
// so tests can verify secure delete overwrites with random (non-zero) data.
static NSData *s_capturedFileDataBeforeDelete = nil;
static IMP s_originalRemoveItemIMP = NULL;

static BOOL swizzled_removeItemAtPath(id self, SEL _cmd, NSString *path, NSError **error) {
    // Read the file contents just before deletion to verify overwrite
    NSData *contents = [NSData dataWithContentsOfFile:path];
    if (contents) {
        s_capturedFileDataBeforeDelete = [contents copy];
    }
    BOOL (*original)(id, SEL, NSString *, NSError **) =
        (BOOL (*)(id, SEL, NSString *, NSError **))s_originalRemoveItemIMP;
    return original(self, _cmd, path, error);
}

static NSData *swizzled_decryptData(id self, SEL _cmd, NSData *record, INKRecordKind kind, NSData *masterKey) {
    NSData *(*original)(id, SEL, NSData *, INKRecordKind, NSData *) =
        (NSData *(*)(id, SEL, NSData *, INKRecordKind, NSData *))s_originalDecryptDataIMP;
    NSData *result = original(self, _cmd, record, kind, masterKey);
    if ([result isKindOfClass:[NSMutableData class]]) {
        s_capturedDecryptedData = (NSMutableData *)result;
    }
    return result;
}

@interface INKWalletStore (StoreTesting)
+ (NSString *)cachePassphraseFrom:(NSString *)passphrase;
@end

@interface INKWalletStoreTests : XCTestCase
@property (nonatomic, strong) INKWalletStore *store;
@property (nonatomic, strong) NSString *testDirectory;
@property (nonatomic, strong) INKBruteForceGuard *guard;
@end

@implementation INKWalletStoreTests

- (void)tearDown {
    // Restore swizzled decryptRecord:as:masterKey: if still active
    if (s_originalDecryptDataIMP != NULL) {
        Method m = class_getClassMethod([INKSecureStorage class],
            @selector(decryptRecord:as:masterKey:));
        method_setImplementation(m, s_originalDecryptDataIMP);
        s_originalDecryptDataIMP = NULL;
    }
    s_capturedDecryptedData = nil;

    // Restore swizzled removeItemAtPath:error: if still active
    if (s_originalRemoveItemIMP != NULL) {
        Method m = class_getInstanceMethod([NSFileManager class],
            @selector(removeItemAtPath:error:));
        method_setImplementation(m, s_originalRemoveItemIMP);
        s_originalRemoveItemIMP = NULL;
    }
    s_capturedFileDataBeforeDelete = nil;

    [super tearDown];
}

- (void)setUp {
    self.testDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"test_wallet_store_%@", [[NSUUID UUID] UUIDString]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.testDirectory
                              withIntermediateDirectories:YES attributes:nil error:nil];
    self.store = [[INKWalletStore alloc] initWithDirectory:self.testDirectory];
    self.guard = [[INKBruteForceGuard alloc] initWithStoragePath:[self.store guardPath]];
}

- (void)testSaveAndLoadMnemonic {
    NSString *mnemonic = @"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
    [self.store saveMnemonic:mnemonic withPassphrase:@"test123"];

    NSString *loaded = [self.store loadMnemonicWithPassphrase:@"test123"];
    XCTAssertEqualObjects(loaded, mnemonic);
}

- (void)testLoadWithWrongPassphraseReturnsNil {
    [self.store saveMnemonic:@"test seed" withPassphrase:@"correct"];
    NSString *loaded = [self.store loadMnemonicWithPassphrase:@"wrong"];
    XCTAssertNil(loaded);
}

- (void)testWalletExistsAfterSave {
    XCTAssertFalse([self.store walletExists]);
    [self.store saveMnemonic:@"test" withPassphrase:@"pass"];
    XCTAssertTrue([self.store walletExists]);
}

- (void)testWipeDestroysAllData {
    [self.store saveMnemonic:@"test" withPassphrase:@"pass"];
    [self.store wipe];
    XCTAssertFalse([self.store walletExists]);
    XCTAssertNil([self.store loadMnemonicWithPassphrase:@"pass"]);
}

- (void)testSaveOverwritesPrevious {
    [self.store saveMnemonic:@"first seed" withPassphrase:@"pass1"];
    [self.store saveMnemonic:@"second seed" withPassphrase:@"pass2"];
    XCTAssertNil([self.store loadMnemonicWithPassphrase:@"pass1"],
                 @"Old passphrase should no longer work");
    XCTAssertEqualObjects([self.store loadMnemonicWithPassphrase:@"pass2"], @"second seed");
}

- (void)testEmptyPassphraseWorks {
    [self.store saveMnemonic:@"test" withPassphrase:@""];
    XCTAssertEqualObjects([self.store loadMnemonicWithPassphrase:@""], @"test");
    XCTAssertNil([self.store loadMnemonicWithPassphrase:@"notempty"]);
}

- (void)testWipeDeletesGuardAndDeviceKeyFiles {
    [self.store saveMnemonic:@"test" withPassphrase:@"pass"];
    NSString *dir = self.testDirectory;

    // Create both legacy and current guard files
    NSString *legacyGuardPath = [dir stringByAppendingPathComponent:@"brute_force_guard.json"];
    NSString *guardPath = [dir stringByAppendingPathComponent:@".ink_s0"];
    NSString *dkPath = [dir stringByAppendingPathComponent:@".ink_dk"];
    [@"fake" writeToFile:legacyGuardPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"fake" writeToFile:guardPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"fake" writeToFile:dkPath atomically:YES encoding:NSUTF8StringEncoding error:nil];

    [self.store wipe];

    NSFileManager *fm = [NSFileManager defaultManager];
    XCTAssertFalse([fm fileExistsAtPath:guardPath], @"Wipe should delete guard file");
    XCTAssertFalse([fm fileExistsAtPath:legacyGuardPath], @"Wipe should delete legacy guard file");
    XCTAssertFalse([fm fileExistsAtPath:dkPath], @"Wipe should delete legacy device key file");
}

- (void)testClearCachedKeysDeletesKeysFile {
    [self.store saveMnemonic:@"seed" address:@"4addr" viewKey:@"vk" spendKey:@"sk" restoreHeight:0 withPassphrase:@"pass"];
    XCTAssertNotNil([self.store loadCachedKeysWithPassphrase:@"pass"],
                    @"Cached keys should exist after save");

    [self.store clearCachedKeys];

    XCTAssertNil([self.store loadCachedKeysWithPassphrase:@"pass"],
                 @"Cached keys should be nil after clearing");
    // Mnemonic should still exist
    XCTAssertNotNil([self.store loadMnemonicWithPassphrase:@"pass"],
                    @"Mnemonic should survive clearCachedKeys");
}

- (void)testSaveCreatesDirectoryIfNeeded {
    // Point at a nested directory that doesn't exist yet
    NSString *nestedDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"nonexistent_%@/subdir", [[NSUUID UUID] UUIDString]]];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:nestedDir]);

    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:nestedDir];
    [store saveMnemonic:@"test mnemonic" withPassphrase:@"pass"];
    XCTAssertTrue([store walletExists], @"Save should create the directory and write the file");
    NSString *loaded = [store loadMnemonicWithPassphrase:@"pass"];
    XCTAssertEqualObjects(loaded, @"test mnemonic",
                          @"Mnemonic should round-trip through a newly created directory");
}

- (void)testLongMnemonicRoundTrip {
    // Long mnemonic round-trip test
    NSString *mnemonic = @"abbey falcon lunar orbit ridge swept vivid nexus plumb hover craft dwell abbey falcon lunar orbit ridge swept vivid nexus plumb hover craft dwell abbey";
    NSString *passphrase = @"a very long passphrase with special chars: !@#$%^&*()_+";
    [self.store saveMnemonic:mnemonic withPassphrase:passphrase];
    XCTAssertEqualObjects([self.store loadMnemonicWithPassphrase:passphrase], mnemonic);
}

- (void)testSaveMnemonicReturnsYESOnSuccess {
    BOOL result = [self.store saveMnemonic:@"test seed" withPassphrase:@"pass"];
    XCTAssertTrue(result, @"saveMnemonic should return YES on successful write");
    XCTAssertTrue([self.store walletExists], @"Wallet file should exist after successful save");
}

- (void)testSaveMnemonicReturnsNOOnWriteFailure {
    // Point at a path that cannot be written to (a file, not a directory)
    NSString *fakePath = @"/nonexistent_root_dir_xyzzy/impossible";
    INKWalletStore *badStore = [[INKWalletStore alloc] initWithDirectory:fakePath];
    BOOL result = [badStore saveMnemonic:@"test seed" withPassphrase:@"pass"];
    XCTAssertFalse(result, @"saveMnemonic should return NO when write fails");
}

- (void)testLoadCachedKeysReturnsNilForNonDictionaryJSON {
    // Write a JSON array (valid JSON, but not a dictionary) encrypted with the passphrase
    NSString *passphrase = @"pass";
    NSData *arrayJSON = [@"[1, 2, 3]" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *encrypted = [INKSecureStorage encryptData:arrayJSON withPassphrase:passphrase];
    NSString *keyCachePath = [self.testDirectory stringByAppendingPathComponent:@"keys.enc"];
    [encrypted writeToFile:keyCachePath atomically:YES];

    NSDictionary *result = [self.store loadCachedKeysWithPassphrase:passphrase];
    XCTAssertNil(result, @"loadCachedKeysWithPassphrase should return nil when JSON is not a dictionary");
}

// Issue 249: decryptData: returns NSMutableData — callers must zero it after use.
- (void)testLoadMnemonicZerosDecryptedBuffer {
    NSString *mnemonic = @"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
    [self.store saveMnemonic:mnemonic withPassphrase:@"pass"];

    // Swizzle decryptRecord:as:masterKey: to capture the returned NSMutableData
    Method m = class_getClassMethod([INKSecureStorage class],
        @selector(decryptRecord:as:masterKey:));
    s_originalDecryptDataIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_decryptData);
    s_capturedDecryptedData = nil;

    NSString *loaded = [self.store loadMnemonicWithPassphrase:@"pass"];
    XCTAssertEqualObjects(loaded, mnemonic, @"Mnemonic should load correctly");

    // Restore before assertions so test failures don't leave swizzle in place
    method_setImplementation(m, s_originalDecryptDataIMP);
    s_originalDecryptDataIMP = NULL;

    XCTAssertNotNil(s_capturedDecryptedData, @"Should have captured the decrypted buffer");
    const uint8_t *bytes = s_capturedDecryptedData.bytes;
    BOOL allZero = YES;
    for (NSUInteger i = 0; i < s_capturedDecryptedData.length; i++) {
        if (bytes[i] != 0) { allZero = NO; break; }
    }
    XCTAssertTrue(allZero,
        @"loadMnemonicWithPassphrase: must zero the decrypted plaintext buffer after converting to NSString");
    s_capturedDecryptedData = nil;
}

- (void)testLoadCachedKeysZerosDecryptedBuffer {
    [self.store saveMnemonic:@"seed" address:@"4addr" viewKey:@"vk" spendKey:@"sk" restoreHeight:0 withPassphrase:@"pass"];

    // Swizzle decryptRecord:as:masterKey: to capture the returned NSMutableData
    Method m = class_getClassMethod([INKSecureStorage class],
        @selector(decryptRecord:as:masterKey:));
    s_originalDecryptDataIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_decryptData);
    s_capturedDecryptedData = nil;

    NSDictionary *keys = [self.store loadCachedKeysWithPassphrase:@"pass"];
    XCTAssertNotNil(keys, @"Cached keys should load correctly");

    // Restore before assertions
    method_setImplementation(m, s_originalDecryptDataIMP);
    s_originalDecryptDataIMP = NULL;

    XCTAssertNotNil(s_capturedDecryptedData, @"Should have captured the decrypted buffer");
    const uint8_t *bytes = s_capturedDecryptedData.bytes;
    BOOL allZero = YES;
    for (NSUInteger i = 0; i < s_capturedDecryptedData.length; i++) {
        if (bytes[i] != 0) { allZero = NO; break; }
    }
    XCTAssertTrue(allZero,
        @"loadCachedKeysWithPassphrase: must zero the decrypted plaintext buffer after JSON parsing");
    s_capturedDecryptedData = nil;
}

// Issue 317: cached keys save/load round-trip in macOS suite.
- (void)testSaveMnemonicWithKeysStoresAndReloads {
    NSString *address = @"4AdUndXHHZ6cfufTMvppY6JwXNouMBzSkbLYfpAV5Usx3skxNgYeYTRJ2H95xnZsXTEe67prQ1PpCKS7kzRMPt1JHKmSGkT";
    NSString *viewKey = @"f359631075708155cc3d92a32b75a7d02a5dcfd7756d92d0e7965e7a1b0e4304";
    NSString *spendKey = @"c7904733c0b4a27a9674cebc46a08905e245b5b3c0e09c8a4c71eb0e53c5d80c";
    NSString *passphrase = @"securepass";

    BOOL saved = [self.store saveMnemonic:@"test seed" address:address viewKey:viewKey spendKey:spendKey restoreHeight:0 withPassphrase:passphrase];
    XCTAssertTrue(saved, @"Save with keys should succeed");

    NSDictionary *keys = [self.store loadCachedKeysWithPassphrase:passphrase];
    XCTAssertNotNil(keys, @"Cached keys should be loadable after save");
    XCTAssertEqualObjects(keys[@"address"], address, @"Address should round-trip");
    XCTAssertEqualObjects(keys[@"viewKey"], viewKey, @"View key should round-trip");
    XCTAssertEqualObjects(keys[@"spendKey"], spendKey, @"Spend key should round-trip");
}

- (void)testLoadCachedKeysWrongPassphraseFails {
    [self.store saveMnemonic:@"test seed" address:@"4addr" viewKey:@"vk" spendKey:@"sk" restoreHeight:0 withPassphrase:@"correct"];

    NSDictionary *keys = [self.store loadCachedKeysWithPassphrase:@"wrong"];
    XCTAssertNil(keys, @"Loading cached keys with the wrong passphrase should return nil");
}

- (void)testSaveMnemonicWithKeysStoresMnemonicToo {
    NSString *mnemonic = @"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
    [self.store saveMnemonic:mnemonic address:@"4addr" viewKey:@"vk" spendKey:@"sk" restoreHeight:0 withPassphrase:@"pass"];

    NSString *loaded = [self.store loadMnemonicWithPassphrase:@"pass"];
    XCTAssertEqualObjects(loaded, mnemonic,
        @"The saveMnemonic variant with keys must also persist the mnemonic");
}

// Issue 293: secureDeleteFile: must overwrite with random data, not zeros.
- (void)testSecureDeleteOverwritesWithRandomNotZeros {
    // Create a file with known content
    NSString *filePath = [self.testDirectory stringByAppendingPathComponent:@"sensitive.dat"];
    NSMutableData *content = [NSMutableData dataWithLength:256];
    memset(content.mutableBytes, 0xAA, content.length);
    [content writeToFile:filePath atomically:YES];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:filePath]);

    // Swizzle NSFileManager removeItemAtPath:error: to read file contents just
    // before deletion. secureDeleteFile: uses POSIX write()+fsync() so we cannot
    // intercept the write itself; instead we verify the on-disk bytes right
    // before unlink.
    Method m = class_getInstanceMethod([NSFileManager class],
        @selector(removeItemAtPath:error:));
    s_originalRemoveItemIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)swizzled_removeItemAtPath);
    s_capturedFileDataBeforeDelete = nil;

    // Invoke the private secureDeleteFile: method directly via performSelector.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    SEL sel = NSSelectorFromString(@"secureDeleteFile:");
    [self.store performSelector:sel withObject:filePath];
#pragma clang diagnostic pop

    // Restore swizzle
    method_setImplementation(m, s_originalRemoveItemIMP);
    s_originalRemoveItemIMP = NULL;

    // File should be deleted
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:filePath],
        @"File should be deleted after secure delete");

    // The file contents captured just before deletion must be random, not the
    // original 0xAA bytes or all zeros.
    XCTAssertNotNil(s_capturedFileDataBeforeDelete,
        @"secureDeleteFile: should have overwritten the file before deleting");
    XCTAssertEqual(s_capturedFileDataBeforeDelete.length, (NSUInteger)256,
        @"Overwrite data should match original file length");

    const uint8_t *bytes = s_capturedFileDataBeforeDelete.bytes;
    BOOL allZero = YES;
    BOOL allOriginal = YES;
    for (NSUInteger i = 0; i < s_capturedFileDataBeforeDelete.length; i++) {
        if (bytes[i] != 0) { allZero = NO; }
        if (bytes[i] != 0xAA) { allOriginal = NO; }
    }
    XCTAssertFalse(allZero,
        @"secureDeleteFile: must overwrite with random data, not zeros");
    XCTAssertFalse(allOriginal,
        @"secureDeleteFile: must overwrite the original content before deletion");
    s_capturedFileDataBeforeDelete = nil;
}

#pragma mark - Issue 406: Thread safety (save vs wipe)

- (void)testConcurrentSaveAndWipeProducesConsistentState {
    // Issue 406: saveMnemonic:address:viewKey:spendKey:withPassphrase: writes
    // wallet.enc then keys.enc. wipe deletes both. If they run concurrently on
    // different threads, wipe can interleave between the two writes, leaving
    // keys.enc orphaned (no wallet.enc).
    //
    // The fix adds @synchronized(self) to both methods. This test verifies that
    // wipe blocks until a concurrent save finishes (or vice versa), so the
    // final state is always consistent.
    //
    // Test sequence:
    // 1. Background thread: saveMnemonic (with @synchronized) — holds lock
    // 2. Second thread: wipe (with @synchronized) — blocks on lock
    // 3. Background releases lock after save completes
    // 4. Wipe runs, cleans up both files
    // Result: wallet.enc absent, keys.enc absent.
    //
    // Without @synchronized in wipe: wipe doesn't block, runs immediately
    // while background holds the lock, then background re-creates files.
    // Result: wallet.enc present (test fails).

    dispatch_semaphore_t saveStarted = dispatch_semaphore_create(0);
    dispatch_semaphore_t proceedWithSave = dispatch_semaphore_create(0);
    dispatch_semaphore_t wipeStarted = dispatch_semaphore_create(0);
    __block BOOL saveDone = NO;
    __block BOOL wipeDone = NO;

    INKWalletStore *store = self.store;

    // Background thread: hold @synchronized(store) via saveMnemonic's internal
    // lock, signal that we're inside, then wait before completing.
    // We simulate the "hold the lock" pattern by acquiring @synchronized
    // ourselves — because saveMnemonic acquires @synchronized(self) internally,
    // and @synchronized is reentrant on the same thread, the inner acquire
    // succeeds. The outer @synchronized blocks other threads.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        @synchronized(store) {
            // Signal that we hold the lock
            dispatch_semaphore_signal(saveStarted);
            // Wait for the test to tell us to proceed
            dispatch_semaphore_wait(proceedWithSave,
                dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
            // Save wallet while holding the lock
            [store saveMnemonic:@"test seed" address:@"4TestAddr"
                        viewKey:@"deadbeef" spendKey:@"cafebabe" restoreHeight:0
                 withPassphrase:@"pass"];
        }
        saveDone = YES;
    });

    // Wait for background to acquire the lock
    dispatch_semaphore_wait(saveStarted,
        dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));

    // Wipe on another thread. With @synchronized(self) in wipe, this blocks
    // until the background thread releases the lock.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Signal that this block is executing — the next call enters
        // @synchronized(store) which will block until save releases the lock.
        dispatch_semaphore_signal(wipeStarted);
        [store wipe];
        wipeDone = YES;
    });

    // Wait until the wipe block has been dispatched and started executing.
    // This replaces the old 50ms sleep (issue 517) — a semaphore is
    // deterministic regardless of CI load.
    dispatch_semaphore_wait(wipeStarted,
        dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));

    // Release the background thread so save completes and lock is released
    dispatch_semaphore_signal(proceedWithSave);

    // Wait for both to finish
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while ((!saveDone || !wipeDone) && [deadline timeIntervalSinceNow] > 0) {
        [NSThread sleepForTimeInterval:0.01];
    }

    XCTAssertTrue(saveDone, @"Background save should complete");
    XCTAssertTrue(wipeDone, @"Wipe should complete");

    // With @synchronized in wipe: save finishes first (held lock), then wipe
    // runs and deletes everything. Final state: no wallet.
    // Without @synchronized in wipe: wipe runs immediately (no contention),
    // then save re-creates files. Final state: wallet exists.
    XCTAssertFalse([self.store walletExists],
        @"Wallet must not exist after wipe. If present, wipe did not "
        @"synchronize with the concurrent save (issue 406)");

    NSString *keysPath = [self.testDirectory
        stringByAppendingPathComponent:@"keys.enc"];
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:keysPath],
        @"keys.enc must not exist after wipe — orphaned key cache (issue 406)");
}

// Issue 466: re-saving mnemonic with nil keys must delete stale keys.enc
- (void)testSaveMnemonicWithNilKeysDeletesStaleKeyCache {
    NSString *mnemonic = @"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
    NSString *oldPass = @"oldpassphrase";
    NSString *newPass = @"newpassphrase";

    // Save with cached keys using old passphrase
    BOOL saved = [self.store saveMnemonic:mnemonic
                                  address:@"addr123"
                                  viewKey:@"vk123"
                                 spendKey:@"sk123" restoreHeight:0
                           withPassphrase:oldPass];
    XCTAssertTrue(saved, @"Initial save with keys should succeed");

    NSString *keyCachePath = [self.testDirectory stringByAppendingPathComponent:@"keys.enc"];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:keyCachePath],
        @"keys.enc should exist after save with keys");

    // Re-save mnemonic with nil keys (simulates passphrase change on legacy wallet)
    BOOL resaved = [self.store saveMnemonic:mnemonic
                                    address:nil
                                    viewKey:nil
                                   spendKey:nil restoreHeight:0
                             withPassphrase:newPass];
    XCTAssertTrue(resaved, @"Re-save with nil keys should succeed");

    // keys.enc must be deleted — otherwise it's encrypted with the old passphrase
    // and undecryptable with either passphrase (issue 466)
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:keyCachePath],
        @"keys.enc must be deleted when re-saving with nil keys to avoid orphaned "
        @"cache encrypted with old passphrase (issue 466)");
}

#pragma mark - Restore height

- (BOOL)saveWithHeight:(uint64_t)height passphrase:(NSString *)passphrase {
    return [self.store saveMnemonic:@"seed" address:@"4addr" viewKey:@"vk" spendKey:@"sk"
                      restoreHeight:height withPassphrase:passphrase];
}

- (void)testRestoreHeightSurvivesSaveAndReload {
    // The last value does not fit in 32 bits: NSUInteger is 32 bits on the phone.
    for (NSNumber *height in @[@0, @1, @3123456, @8589934592ULL]) {
        XCTAssertTrue([self saveWithHeight:height.unsignedLongLongValue passphrase:@"pass"]);
        // A new store object, as after a relaunch
        INKWalletStore *reopened = [[INKWalletStore alloc] initWithDirectory:self.testDirectory];
        NSDictionary *keys = [reopened loadCachedKeysWithPassphrase:@"pass"];
        XCTAssertEqualObjects(keys[INKRestoreHeightKey], height);
        XCTAssertEqualObjects(keys[@"address"], @"4addr");
        XCTAssertEqualObjects(keys[@"viewKey"], @"vk");
        XCTAssertEqualObjects(keys[@"spendKey"], @"sk");
    }
}

- (void)testRestoreHeightIsOnlyInsideTheEncryptedRecord {
    NSDictionary *defaultsBefore = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    XCTAssertTrue([self saveWithHeight:3123456 passphrase:@"pass"]);
    XCTAssertEqualObjects([self.store loadCachedKeysWithPassphrase:@"pass"][INKRestoreHeightKey], @3123456);
    XCTAssertEqualObjects([[NSUserDefaults standardUserDefaults] dictionaryRepresentation], defaultsBefore);

    // No new file, and nothing readable in the two existing ones
    NSArray *files = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.testDirectory error:nil]
        sortedArrayUsingSelector:@selector(compare:)];
    XCTAssertEqualObjects(files, (@[@"keys.enc", @"wallet.enc"]));
    for (NSString *file in files) {
        NSData *data = [NSData dataWithContentsOfFile:[self.testDirectory stringByAppendingPathComponent:file]];
        for (NSString *text in @[@"restoreHeight", @"3123456"]) {
            XCTAssertEqual([data rangeOfData:[text dataUsingEncoding:NSUTF8StringEncoding]
                                     options:0 range:NSMakeRange(0, data.length)].location,
                           (NSUInteger)NSNotFound, @"%@ is readable in %@", text, file);
        }
    }
    XCTAssertEqualObjects([self.store loadMnemonicWithPassphrase:@"pass"], @"seed");
}

/// Writes keys.enc as an older version did, encrypted with the raw passphrase.
- (void)writeKeyRecord:(NSString *)json passphrase:(NSString *)passphrase {
    NSData *encrypted = [INKSecureStorage encryptData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                       withPassphrase:passphrase];
    [encrypted writeToFile:[self.testDirectory stringByAppendingPathComponent:@"keys.enc"] atomically:YES];
}

- (void)testRecordWithoutRestoreHeightLoadsWithHeightZero {
    [self writeKeyRecord:@"{\"address\":\"4addr\",\"viewKey\":\"vk\",\"spendKey\":\"sk\"}" passphrase:@"pass"];
    NSString *path = [self.testDirectory stringByAppendingPathComponent:@"keys.enc"];
    NSData *record = [NSData dataWithContentsOfFile:path];
    for (int i = 0; i < 2; i++) {
        NSDictionary *keys = [self.store loadCachedKeysWithPassphrase:@"pass"];
        XCTAssertEqualObjects(keys[INKRestoreHeightKey], @0);
        XCTAssertEqualObjects(keys[@"address"], @"4addr");
        XCTAssertEqualObjects(keys[@"viewKey"], @"vk");
        XCTAssertEqualObjects(keys[@"spendKey"], @"sk");
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], record, @"Only a save changes the files");
    }
}

- (void)testUnusableRestoreHeightLoadsAsZero {
    for (NSString *value in @[@"\"3123456\"", @"-5", @"null", @"[1]"]) {
        [self writeKeyRecord:[NSString stringWithFormat:
            @"{\"address\":\"4addr\",\"viewKey\":\"vk\",\"spendKey\":\"sk\",\"restoreHeight\":%@}", value]
                  passphrase:@"pass"];
        NSDictionary *keys = [self.store loadCachedKeysWithPassphrase:@"pass"];
        XCTAssertEqualObjects(keys[@"address"], @"4addr");
        XCTAssertEqualObjects(keys[INKRestoreHeightKey], @0, @"%@", value);
    }
}

#pragma mark - What an entered passphrase turned out to be

- (void)testCheckingAPassphraseTellsAWrongOneFromAWalletFileThatIsUnreadableOrDamaged {
    NSString *path = [self.testDirectory stringByAppendingPathComponent:@"wallet.enc"];
    INKPassphraseVerdict (^check)(NSString *) = ^(NSString *passphrase) {
        NSMutableString *mnemonic = nil;
        INKPassphraseVerdict verdict = [self.store checkPassphrase:passphrase countedBy:self.guard mnemonic:&mnemonic
                                                              keys:NULL keysUnreadable:NULL];
        XCTAssertEqualObjects(mnemonic, verdict == INKPassphraseCorrect ? @"seed words" : nil);
        BOOL explained = [INKWalletStore warningForVerdict:verdict] != nil;
        XCTAssertEqual(explained, verdict != INKPassphraseCorrect && verdict != INKPassphraseWrong);
        return verdict;
    };
    for (NSNumber *withKeys in @[@NO, @YES]) {
        XCTAssertTrue([self.store saveMnemonic:@"seed words" address:withKeys.boolValue ? @"4addr" : nil
            viewKey:@"vk" spendKey:@"sk" restoreHeight:7 withPassphrase:@"pass"]);
        XCTAssertEqual(check(@"pass"), INKPassphraseCorrect);
        XCTAssertEqual(check(@"wrong"), INKPassphraseWrong);

        XCTAssertEqual(chmod([path fileSystemRepresentation], 0), 0, @"Precondition");
        XCTAssertEqual(check(@"pass"), INKPassphraseNotChecked);
        XCTAssertEqual(check(@"wrong"), INKPassphraseNotChecked);
        XCTAssertEqual(chmod([path fileSystemRepresentation], 0600), 0);

        // Without a key record nothing shows that the passphrase was right.
        NSMutableData *file = [NSMutableData dataWithContentsOfFile:path];
        ((uint8_t *)file.mutableBytes)[file.length - 1] ^= 1;
        XCTAssertTrue([file writeToFile:path atomically:YES]);
        XCTAssertEqual(check(@"pass"), withKeys.boolValue ? INKPassphraseCorrectButWalletDamaged : INKPassphraseWrong);
        XCTAssertEqual(check(@"wrong"), INKPassphraseWrong);
    }
    XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:path error:nil], @"Precondition");
    XCTAssertEqual(check(@"pass"), INKPassphraseNotChecked, @"A missing file was not read either");
}

- (void)testCheckingAPassphraseReturnsTheKeysAndSaysWhenTheirFileCannotBeRead {
    NSString *path = [self.testDirectory stringByAppendingPathComponent:@"keys.enc"];
    NSDictionary *keys = nil;
    BOOL unreadable = YES;
    [self.store saveMnemonic:@"seed words" withPassphrase:@"pass"];
    XCTAssertEqual([self.store checkPassphrase:@"pass" countedBy:self.guard mnemonic:NULL keys:&keys keysUnreadable:&unreadable],
                   INKPassphraseCorrect);
    XCTAssertNil(keys);
    XCTAssertFalse(unreadable, @"There is none");

    [self.store saveMnemonic:@"seed words" address:@"4addr" viewKey:@"vk" spendKey:@"sk"
               restoreHeight:7 withPassphrase:@"pass"];
    unreadable = YES;
    XCTAssertEqual([self.store checkPassphrase:@"pass" countedBy:self.guard mnemonic:NULL keys:&keys keysUnreadable:&unreadable],
                   INKPassphraseCorrect);
    XCTAssertEqualObjects(keys[INKRestoreHeightKey], @7);
    XCTAssertFalse(unreadable);

    XCTAssertEqual(chmod([path fileSystemRepresentation], 0), 0, @"Precondition");
    XCTAssertEqual([self.store checkPassphrase:@"pass" countedBy:self.guard mnemonic:NULL keys:&keys keysUnreadable:&unreadable],
                   INKPassphraseCorrect);
    XCTAssertNil(keys);
    XCTAssertTrue(unreadable);
}

#pragma mark - The two files of a save

- (NSString *)path:(NSString *)name {
    return [self.testDirectory stringByAppendingPathComponent:name];
}

- (NSData *)fileNamed:(NSString *)name {
    return [NSData dataWithContentsOfFile:[self path:name]];
}

/// Puts these two files in place; nil for none.
- (void)setWallet:(NSData *)wallet keys:(NSData *)keys {
    for (NSString *name in @[@"wallet.enc", @"keys.enc"]) {
        NSData *data = [name isEqual:@"wallet.enc"] ? wallet : keys;
        [[NSFileManager defaultManager] removeItemAtPath:[self path:name] error:nil];
        if (data) XCTAssertTrue([data writeToFile:[self path:name] atomically:YES]);
    }
}

- (NSData *)saltOf:(NSString *)name {
    return [INKSecureStorage saltOfRecord:[self fileNamed:name]];
}

/// Replaces 600,000 rounds of PBKDF2 with one HMAC until the test ends.
- (void)makeKeyDerivationQuick {
    Method method = class_getClassMethod([INKSecureStorage class], @selector(deriveKeyFromPassphrase:salt:));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(
        ^NSMutableData *(id cls, NSString *passphrase, NSData *salt) {
            (void)cls;
            NSData *pass = [passphrase dataUsingEncoding:NSUTF8StringEncoding];
            NSMutableData *key = [NSMutableData dataWithLength:32];
            CCHmac(kCCHmacAlgSHA256, pass.bytes, pass.length, salt.bytes, salt.length, key.mutableBytes);
            return key;
        }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
}

/// The verdict on `passphrase` as a first attempt.
- (INKPassphraseVerdict)check:(NSString *)passphrase keys:(NSDictionary **)keys {
    return [self check:passphrase after:0 keys:keys];
}

/// The same after `before` wrong ones, the last of them long ago.
- (INKPassphraseVerdict)check:(NSString *)passphrase after:(NSInteger)before keys:(NSDictionary **)keys {
    [self.guard reset];
    for (NSInteger i = 0; i < before; i++) [self.guard recordFailedAttempt];
    if (before > 0) [self.guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];
    return [self.store checkPassphrase:passphrase countedBy:self.guard mnemonic:NULL keys:keys keysUnreadable:NULL];
}

- (void)testAWalletOfTheOlderFormatOpens {
    [self setWallet:INKDataFromHex(kINKOldWalletFile) keys:INKDataFromHex(kINKOldKeysFile)];
    NSMutableString *seed = nil;
    NSDictionary *keys = nil;
    XCTAssertEqual([self.store checkPassphrase:kINKFilePassphrase countedBy:self.guard mnemonic:&seed keys:&keys
                                keysUnreadable:NULL], INKPassphraseCorrect);
    XCTAssertEqualObjects(seed, kINKFileSeed);
    XCTAssertEqual([seed componentsSeparatedByString:@" "].count, (NSUInteger)25);
    XCTAssertEqualObjects(keys, (@{@"address": kINKFileAddress, @"viewKey": kINKFileViewKey,
                                   @"spendKey": kINKFileSpendKey, INKRestoreHeightKey: @3123456}));
    XCTAssertEqual([self check:@"wrong" keys:&keys], INKPassphraseWrong);
    XCTAssertEqualObjects([self fileNamed:@"wallet.enc"], INKDataFromHex(kINKOldWalletFile), @"Only read");
    XCTAssertEqualObjects([self fileNamed:@"keys.enc"], INKDataFromHex(kINKOldKeysFile), @"Only read");
}

- (void)testBothFilesOfASaveShareASaltThatIsNewEachTime {
    [self makeKeyDerivationQuick];
    NSMutableSet *salts = [NSMutableSet set], *ivs = [NSMutableSet set];
    for (int i = 0; i < 20; i++) {
        XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
        NSData *salt = [self saltOf:@"wallet.enc"];
        XCTAssertNotNil(salt);
        XCTAssertEqualObjects([self saltOf:@"keys.enc"], salt);
        if (salt) [salts addObject:salt];
        for (NSString *name in @[@"wallet.enc", @"keys.enc"]) {
            [ivs addObject:[[self fileNamed:name] subdataWithRange:NSMakeRange(20, 16)]];
        }
    }
    XCTAssertEqual(salts.count, (NSUInteger)20);
    XCTAssertEqual(ivs.count, (NSUInteger)40);
}

- (void)testAPassphraseChangeToTheSamePassphraseUsesNewKeys {
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    NSData *before = [self saltOf:@"wallet.enc"];
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    XCTAssertNotNil(before);
    XCTAssertNotNil([self saltOf:@"wallet.enc"]);
    XCTAssertNotEqualObjects([self saltOf:@"wallet.enc"], before);
}

- (void)testNeedsSavingAgain {
    [self makeKeyDerivationQuick];
    NSData *oldWallet = INKDataFromHex(kINKOldWalletFile), *oldKeys = INKDataFromHex(kINKOldKeysFile);
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    NSData *wallet = [self fileNamed:@"wallet.enc"], *keys = [self fileNamed:@"keys.enc"];
    XCTAssertFalse([self.store needsSavingAgain], @"a new pair");
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    NSData *otherKeys = [self fileNamed:@"keys.enc"];

    [self setWallet:oldWallet keys:oldKeys];
    XCTAssertTrue([self.store needsSavingAgain], @"an old pair");
    [self setWallet:oldWallet keys:keys];
    XCTAssertTrue([self.store needsSavingAgain], @"old and new");
    [self setWallet:wallet keys:oldKeys];
    XCTAssertTrue([self.store needsSavingAgain], @"new and old");
    [self setWallet:wallet keys:otherKeys];
    XCTAssertTrue([self.store needsSavingAgain], @"two saves");
    [self setWallet:wallet keys:nil];
    XCTAssertTrue([self.store needsSavingAgain], @"no key record");

    // Nothing to save, or something that a save might destroy.
    [self setWallet:nil keys:nil];
    XCTAssertFalse([self.store needsSavingAgain], @"no wallet");
    for (NSArray *pair in @[@[oldWallet, oldKeys], @[wallet, keys], @[wallet, oldKeys]]) {
        for (NSString *name in @[@"wallet.enc", @"keys.enc"]) {
            [self setWallet:pair[0] keys:pair[1]];
            XCTAssertEqual(chmod([[self path:name] fileSystemRepresentation], 0), 0);
            XCTAssertFalse([self.store needsSavingAgain], @"%@ is unreadable", name);
        }
    }
    [self setWallet:oldWallet keys:oldKeys];
    [self.store wipe];
    XCTAssertFalse([self.store needsSavingAgain], @"after a wipe");
}

// Both keys may have been derived from the same passphrase and still belong to
// different wallets. A wrong restore height hides funds.
- (void)testFilesFromDifferentSavesAreNotAPair {
    [self makeKeyDerivationQuick];
    NSString *other = @"other passphrase";
    NSMutableArray *saves = [NSMutableArray array]; // [wallet.enc, keys.enc, passphrase, address]
    for (NSArray *save in @[@[@"pass", @"4a"], @[@"pass", @"4b"], @[other, @"4c"]]) {
        XCTAssertTrue([self.store saveMnemonic:@"seed" address:save[1] viewKey:@"vk" spendKey:@"sk"
                                 restoreHeight:7 withPassphrase:save[0]]);
        [saves addObject:@[[self fileNamed:@"wallet.enc"], [self fileNamed:@"keys.enc"], save[0], save[1]]];
    }
    NSData *json = [@"{\"address\":\"4old\",\"viewKey\":\"vk\",\"spendKey\":\"sk\",\"restoreHeight\":7}"
        dataUsingEncoding:NSUTF8StringEncoding];
    [saves addObject:@[
        [INKSecureStorage encryptData:[@"seed" dataUsingEncoding:NSUTF8StringEncoding] withPassphrase:@"pass"],
        [INKSecureStorage encryptData:json withPassphrase:[INKWalletStore cachePassphraseFrom:@"pass"]], @"pass", @"4old"]];

    for (NSArray *wallet in saves) {
        for (NSArray *keyFile in saves) {
            for (NSString *passphrase in @[@"pass", other]) {
                [self setWallet:wallet[0] keys:keyFile[1]];
                BOOL opensWallet = [wallet[2] isEqual:passphrase], opensKeys = [keyFile[2] isEqual:passphrase];
                // The last attempt opens the key record in any case.
                for (NSNumber *before in @[@0, @9]) {
                    NSString *what = [NSString stringWithFormat:@"wallet of %@, keys of %@, %@, after %@",
                        wallet[3], keyFile[3], passphrase, before];
                    NSDictionary *keys = nil;
                    XCTAssertEqual([self check:passphrase after:before.integerValue keys:&keys],
                        opensWallet ? INKPassphraseCorrect
                        : opensKeys ? INKPassphraseCorrectButWalletDamaged : INKPassphraseWrong, @"%@", what);
                    XCTAssertEqualObjects(keys[@"address"], opensWallet && wallet == keyFile ? wallet[3] : nil, @"%@", what);
                }
            }
        }
    }
}

/// `data` with each byte altered in turn; the version number also into the
/// numbers of the other formats.
- (void)alterEachByteOf:(NSData *)data then:(void (^)(NSData *altered, NSString *what))block {
    for (NSUInteger i = 0; i < data.length; i++) {
        for (NSNumber *bits in i == 3 ? @[@1, @2, @0x80] : @[@1]) {
            NSMutableData *altered = [data mutableCopy];
            ((uint8_t *)altered.mutableBytes)[i] ^= bits.unsignedCharValue;
            block(altered, [NSString stringWithFormat:@"byte %lu ^ %@", (unsigned long)i, bits]);
        }
    }
}

- (void)testDamageAnywhereInTheWalletFileIsToldFromAWrongPassphrase {
    [self makeKeyDerivationQuick];
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    [self alterEachByteOf:[self fileNamed:@"wallet.enc"] then:^(NSData *altered, NSString *what) {
        XCTAssertTrue([altered writeToFile:[self path:@"wallet.enc"] atomically:YES]);
        XCTAssertEqual([self check:@"pass" keys:NULL], INKPassphraseCorrectButWalletDamaged, @"%@", what);
        XCTAssertEqual([self.guard failedAttemptCount], (NSInteger)0, @"%@", what);
        XCTAssertEqual([self check:@"wrong" keys:NULL], INKPassphraseWrong, @"%@", what);
        XCTAssertEqual([self.guard failedAttemptCount], (NSInteger)1, @"%@", what);
    }];
}

- (void)testDamageAnywhereInTheKeyFileGivesNoKeys {
    [self makeKeyDerivationQuick];
    XCTAssertTrue([self saveWithHeight:7 passphrase:@"pass"]);
    [self alterEachByteOf:[self fileNamed:@"keys.enc"] then:^(NSData *altered, NSString *what) {
        XCTAssertTrue([altered writeToFile:[self path:@"keys.enc"] atomically:YES]);
        NSDictionary *keys = nil;
        XCTAssertEqual([self check:@"pass" keys:&keys], INKPassphraseCorrect, @"%@", what);
        XCTAssertNil(keys, @"%@", what);
    }];
}

#pragma mark - The build that is installed

/// The files that a build in use wrote. The guard gets that build's device key, and
/// making another would fail the test. Neither touches the Keychain.
- (NSString *)directoryOfTheInstalledBuild {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"test_installed_" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSFileManager *files = [NSFileManager defaultManager];
    XCTAssertTrue([files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]);
    NSDictionary *contents = @{ @"wallet.enc": kINKInstalledWalletFile, @"keys.enc": kINKInstalledKeysFile,
                                @".ink_s0": kINKInstalledCounterFile };
    for (NSString *name in contents) {
        XCTAssertTrue([INKDataFromHex(contents[name]) writeToFile:[directory stringByAppendingPathComponent:name] atomically:YES]);
    }
    Method load = class_getInstanceMethod([INKBruteForceGuard class], NSSelectorFromString(@"loadDeviceKeyFromKeychain:"));
    Method add = class_getInstanceMethod([INKBruteForceGuard class], NSSelectorFromString(@"addDeviceKeyToKeychain:"));
    IMP oldLoad = method_setImplementation(load, imp_implementationWithBlock(
        ^OSStatus(id __unused me, NSString *__autoreleasing *key) { *key = kINKInstalledDeviceKey; return errSecSuccess; }));
    IMP oldAdd = method_setImplementation(add, imp_implementationWithBlock(^OSStatus(id __unused me, NSString *__unused key) {
        XCTFail(@"The key is there already");
        return errSecDuplicateItem;
    }));
    [self addTeardownBlock:^{
        method_setImplementation(load, oldLoad);
        method_setImplementation(add, oldAdd);
        [files removeItemAtPath:directory error:nil];
    }];
    return directory;
}

- (void)testAWalletOfTheInstalledBuildOpensAndKeepsItsCount {
    NSString *directory = [self directoryOfTheInstalledBuild];
    INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:directory];
    XCTAssertTrue([store walletExists]);
    XCTAssertFalse([store needsSavingAgain]);
    INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)3);
    XCTAssertFalse([guard shouldWipe]);
    XCTAssertTrue([guard isDelayElapsed]);
    XCTAssertNil([guard lostCountWarning]);
    NSString *counter = [directory stringByAppendingPathComponent:@".ink_s0"];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:counter], INKDataFromHex(kINKInstalledCounterFile),
        @"Starting the app changes nothing");

    // One more wrong one is the fourth, and stays that for the next start.
    XCTAssertEqual([store checkPassphrase:@"not the passphrase" countedBy:guard mnemonic:NULL keys:NULL keysUnreadable:NULL],
                   INKPassphraseWrong);
    XCTAssertFalse([guard shouldWipe]);
    guard = [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
    XCTAssertEqual([guard failedAttemptCount], (NSInteger)4);
    [guard setLastAttemptTimestamp:[NSDate dateWithTimeIntervalSince1970:1000]];

    NSMutableString *seed = nil;
    NSDictionary *keys = nil;
    BOOL unreadable = YES;
    XCTAssertEqual([store checkPassphrase:kINKFilePassphrase countedBy:guard mnemonic:&seed keys:&keys keysUnreadable:&unreadable],
                   INKPassphraseCorrect);
    XCTAssertEqualObjects(seed, kINKFileSeed);
    XCTAssertEqualObjects(keys[@"address"], kINKFileAddress);
    XCTAssertEqualObjects(keys[@"viewKey"], kINKFileViewKey);
    XCTAssertEqualObjects(keys[@"spendKey"], kINKFileSpendKey);
    XCTAssertEqualObjects(keys[INKRestoreHeightKey], @3123456);
    XCTAssertFalse(unreadable);
    XCTAssertEqual([[[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]] failedAttemptCount], (NSInteger)0);
    for (NSString *name in @[@"wallet.enc", @"keys.enc"]) {
        NSString *hex = [name isEqualToString:@"wallet.enc"] ? kINKInstalledWalletFile : kINKInstalledKeysFile;
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:name]], INKDataFromHex(hex));
    }
}

// Each trouble that this version treats differently from the one that wrote the files.
- (void)testAWalletOfTheInstalledBuildSurvivesTroubleWithItsCounter {
    __block NSTimeInterval uptime = 5000;
    Method method = class_getClassMethod([INKBruteForceGuard class], NSSelectorFromString(@"uptime"));
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^NSTimeInterval(id cls) { (void)cls; return uptime; }));
    [self addTeardownBlock:^{ method_setImplementation(method, original); }];
    for (NSString *trouble in @[@"unreadable for a while", @"unreadable for good", @"damaged"]) {
        uptime = 5000;
        NSString *directory = [self directoryOfTheInstalledBuild];
        NSString *counter = [directory stringByAppendingPathComponent:@".ink_s0"];
        BOOL damaged = [trouble isEqual:@"damaged"];
        if (damaged) {
            XCTAssertTrue([[NSData dataWithBytes:"damaged" length:7] writeToFile:counter atomically:YES]);
        } else {
            XCTAssertEqual(chmod([counter fileSystemRepresentation], 0), 0);
        }
        INKWalletStore *store = [[INKWalletStore alloc] initWithDirectory:directory];
        INKBruteForceGuard *guard = [[INKBruteForceGuard alloc] initWithStoragePath:[store guardPath]];
        INKPassphraseVerdict (^enter)(void) = ^{
            return [store checkPassphrase:kINKFilePassphrase countedBy:guard mnemonic:NULL keys:NULL keysUnreadable:NULL];
        };
        XCTAssertEqual(enter(), INKPassphraseTooSoon, @"%@", trouble);
        XCTAssertFalse([guard shouldWipe], @"%@", trouble);
        BOOL forAWhile = [trouble isEqual:@"unreadable for a while"];
        if (forAWhile) {
            XCTAssertEqual(chmod([counter fileSystemRepresentation], 0600), 0);
            XCTAssertEqualObjects([NSData dataWithContentsOfFile:counter], INKDataFromHex(kINKInstalledCounterFile));
        } else {
            uptime += 3599;
            XCTAssertEqual(enter(), INKPassphraseTooSoon, @"%@", trouble);
            uptime += 1;
        }
        XCTAssertEqual(enter(), INKPassphraseCorrect, @"%@", trouble);
        XCTAssertEqual([guard attemptsNotShown], (NSInteger)(forAWhile ? 3 : 0), @"%@", trouble);
    }
}

@end
