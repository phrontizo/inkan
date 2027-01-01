#import "INKWalletStore.h"
#import "INKSecureStorage.h"
#import "INKBruteForceGuard.h"
#import "../Utilities/INKSecurityUtils.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

// Issue 296: Domain separator for the key record in the older file format.
// HMAC-SHA256(passphrase, domain) produces a derived passphrase that is
// cryptographically independent of the raw passphrase used for wallet.enc.
static NSString *const kKeyCacheDomain = @"inkan-keys-cache";

NSString * const INKLastSyncedTimestampKey = @"INKLastSyncedTimestamp";
NSString * const INKCakeConnectedKey = @"cakeConnected";
NSString * const INKBackupUnconfirmedKey = @"INKBackupUnconfirmed";
NSString * const INKRestoreHeightKey = @"restoreHeight";

NSString * const INKWipeFailedMessage =
    @"The wallet could not be erased. Its files, or some of them, are still on this phone. "
    @"Restart the phone, then try again.";

static NSString *const kWalletFilename = @"wallet.enc";
static NSString *const kKeyCacheFilename = @"keys.enc";
// How a save replaces both files, so that they never belong to different
// passphrases. iOS can stop the app between any two steps.
//   1. The new wallet record is written to wallet.enc.new.
//   2. keys.enc is renamed to keys.enc.old. If there is no keys.enc, an empty
//      keys.enc.old records that.
//   3. The new keys.enc is written, unless there are no keys to save.
//   4. wallet.enc.new is renamed to wallet.enc. The save takes effect here, all
//      at once; it is the last step that can fail.
//   5. keys.enc.old is deleted.
// So wallet.enc.new says that a save has not taken effect and is to be undone,
// and keys.enc.old alone says that one has. See -finishInterruptedSave.
static NSString *const kNewWalletFilename = @"wallet.enc.new";
static NSString *const kOldKeyCacheFilename = @"keys.enc.old";
static NSString *const kGuardFilename = @".ink_s0";
static NSString *const kLegacyGuardFilename = @"brute_force_guard.json";
// In the key record
static NSString *const kViewKey = @"viewKey";
static NSString *const kSpendKey = @"spendKey";

@interface INKWalletStore ()
@property (nonatomic, copy) NSString *directory;
@end

@implementation INKWalletStore

// Issue 296: the passphrase that keys.enc is encrypted with in the older file
// format, so that its key is not that of wallet.enc. Only for reading: a
// record of the present format has keys of its own (see INKRecordKind).
//
// derivedPassphrase = hex(HMAC-SHA256(passphrase_bytes, "inkan-keys-cache"))
// It opens the key record as the passphrase itself does: the caller erases it.
+ (NSMutableString *)cachePassphraseFrom:(NSString *)passphrase {
    NSMutableData *key = INKSecretBytes(passphrase, NO);
    NSData *domain = [kKeyCacheDomain dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t hmac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length,
           domain.bytes, domain.length, hmac);
    [INKSecureStorage zeroData:key];
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        snprintf(hex + i * 2, 3, "%02x", hmac[i]);
    }
    NSMutableString *derived = INKSecretString(hex, sizeof(hex) - 1);
    INKZeroBytes(hmac, sizeof(hmac));
    INKZeroBytes(hex, sizeof(hex));
    return derived;
}

- (instancetype)initWithDirectory:(NSString *)directory {
    self = [super init];
    if (self) {
        self.directory = directory;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        [self migrateGuardFilename];
        @synchronized(self) {
            if ([self finishInterruptedSave]) [self finishInterruptedWipe];
            [self protectWalletFiles];
        }
    }
    return self;
}

#pragma mark - File operations

/// Writes a file that must not exist yet. YES means that it is on the disk and
/// reads back as `data`. After NO there may be a part of it.
- (BOOL)writeNewFile:(NSData *)data at:(NSString *)path {
    int fd = open([path fileSystemRepresentation], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    INKProtectFile(path); // before there is anything in it
    BOOL written = INKWriteAndFlush(fd, data);
    if (close(fd) != 0) written = NO;
    return written && [[NSData dataWithContentsOfFile:path] isEqualToData:data];
}

/// For files that an earlier version made, or a save when iOS did not allow it.
///
/// The counter is not among them. Its key in the Keychain is not available either
/// before the passcode has been entered once, so nobody could read more without a
/// class of its own. And whoever can start other software on the phone can delete
/// it, which no class prevents.
/// Nor is the directory: on a jailbroken phone other programs use it too.
- (void)protectWalletFiles {
    for (NSString *path in @[[self walletPath], [self keyCachePath], [self newWalletPath], [self oldKeyCachePath]]) {
        INKProtectFile(path);
    }
}

/// Renames in one step, replacing what is at `to`.
- (BOOL)moveFile:(NSString *)from to:(NSString *)to {
    if (rename([from fileSystemRepresentation], [to fileSystemRepresentation]) != 0) return NO;
    INKFlushDirectory(self.directory);
    return YES;
}

/// Overwrites and deletes a file. YES means that it is gone.
- (BOOL)removeFile:(NSString *)path {
    struct stat info;
    if (lstat([path fileSystemRepresentation], &info) == 0 &&
        (!S_ISREG(info.st_mode) || info.st_nlink > 1)) {
        // Overwriting a link would destroy the file it leads to.
        unlink([path fileSystemRepresentation]);
    } else {
        NSError *err = nil;
        if (!INKSecureDeleteFileAtPath(path, &err) && err) {
            NSLog(@"[INKWalletStore] %@", [err localizedDescription]);
        }
    }
    return !INKFileIsPresent(path);
}

/// Undoes a save that did not take effect, or deletes what is left of one that
/// did. Call it with the lock held. Returns NO if something is still left, which
/// the next call tries again; loading works all the same, see
/// -currentKeyCachePath. It can itself be stopped after any step.
- (BOOL)finishInterruptedSave {
    if (INKFileIsPresent([self newWalletPath])) {
        if (INKFileIsPresent([self oldKeyCachePath])) {
            BOOL removed = !INKFileIsPresent([self keyCachePath]) || [self removeFile:[self keyCachePath]];
            BOOL restored = [self isEmptyFile:[self oldKeyCachePath]]
                ? removed && [self removeFile:[self oldKeyCachePath]]
                : [self moveFile:[self oldKeyCachePath] to:[self keyCachePath]];
            // wallet.enc.new marks the save as undecided: it goes last.
            if (!restored) return NO;
        }
        return [self removeFile:[self newWalletPath]];
    }
    return !INKFileIsPresent([self oldKeyCachePath]) || [self removeFile:[self oldKeyCachePath]];
}

- (BOOL)isEmptyFile:(NSString *)path {
    struct stat info;
    return lstat([path fileSystemRepresentation], &info) == 0 && S_ISREG(info.st_mode) && info.st_size == 0;
}

/// The key record that belongs to wallet.enc, even if an interrupted save
/// could not be undone.
- (NSString *)currentKeyCachePath {
    BOOL undecided = INKFileIsPresent([self newWalletPath]) && INKFileIsPresent([self oldKeyCachePath]);
    return undecided ? [self oldKeyCachePath] : [self keyCachePath];
}

#pragma mark - Paths

- (NSString *)walletPath {
    return [self.directory stringByAppendingPathComponent:kWalletFilename];
}

- (NSString *)keyCachePath {
    return [self.directory stringByAppendingPathComponent:kKeyCacheFilename];
}

- (NSString *)newWalletPath {
    return [self.directory stringByAppendingPathComponent:kNewWalletFilename];
}

- (NSString *)oldKeyCachePath {
    return [self.directory stringByAppendingPathComponent:kOldKeyCacheFilename];
}

#pragma mark - Saving

- (BOOL)saveMnemonic:(NSString *)mnemonic
             address:(NSString *)address
             viewKey:(NSString *)viewKey
            spendKey:(NSString *)spendKey
       restoreHeight:(uint64_t)restoreHeight
      withPassphrase:(NSString *)passphrase {
    if (mnemonic.length == 0 || !passphrase) return NO;
    // Issue 406: @synchronized prevents wipe from running during a save, which
    // would then put a wallet back. That includes the encryption.
    @synchronized(self) {
        // Encrypt everything before any file is touched. The salt is new each
        // time: it also says which two files belong together.
        NSData *salt = [INKSecureStorage randomSalt];
        NSMutableData *masterKey = salt ? [INKSecureStorage deriveKeyFromPassphrase:passphrase salt:salt] : nil;
        if (!masterKey) return NO;
        NSMutableData *plaintext = INKSecretBytes(mnemonic, NO);
        NSData *walletRecord = [INKSecureStorage encryptData:plaintext as:INKRecordWallet
                                                   masterKey:masterKey salt:salt];
        [INKSecureStorage zeroData:plaintext];

        // Issue 466: without all three keys there is no key record. The one of
        // the wallet that is replaced goes, as no passphrase would open it.
        BOOL withKeys = (address && viewKey && spendKey);
        NSData *keyRecord = nil;
        if (withKeys) {
            keyRecord = [self keyRecordWithKeys:@{@"address": address, kViewKey: viewKey,
                                                  kSpendKey: spendKey, INKRestoreHeightKey: @(restoreHeight)}
                                      masterKey:masterKey salt:salt];
        }
        [INKSecureStorage zeroData:masterKey];
        if (!walletRecord || (withKeys && !keyRecord)) return NO;

        if (![self finishInterruptedSave]) {
            NSLog(@"INKWalletStore: the files of an interrupted save cannot be removed");
            return NO;
        }
        if (![self replaceWalletWith:walletRecord keys:keyRecord]) {
            NSLog(@"INKWalletStore: failed to save the wallet; the previous one stays");
            [self finishInterruptedSave];
            return NO;
        }
        // The save has taken effect. If this fails, the next load does it.
        [self finishInterruptedSave];
        return YES;
    }
}

/// Steps 1 to 4 of a save, described at kNewWalletFilename.
- (BOOL)replaceWalletWith:(NSData *)walletRecord keys:(NSData *)keyRecord {
    if (![self writeNewFile:walletRecord at:[self newWalletPath]]) return NO;
    INKFlushDirectory(self.directory);
    BOOL setAside = INKFileIsPresent([self keyCachePath])
        ? [self moveFile:[self keyCachePath] to:[self oldKeyCachePath]]
        : [self writeNewFile:[NSData data] at:[self oldKeyCachePath]];
    if (!setAside) return NO;
    if (keyRecord && ![self writeNewFile:keyRecord at:[self keyCachePath]]) return NO;
    INKFlushDirectory(self.directory);
    return [self moveFile:[self newWalletPath] to:[self walletPath]];
}

/// The encrypted key record.
- (NSData *)keyRecordWithKeys:(NSDictionary *)keys masterKey:(NSData *)masterKey salt:(NSData *)salt {
    NSMutableData *plaintext = INKJSONWithSecrets(keys, @[kViewKey, kSpendKey], 0);
    if (!plaintext) {
        NSLog(@"INKWalletStore: JSON serialization of cached keys failed");
        return nil;
    }
    NSData *record = [INKSecureStorage encryptData:plaintext as:INKRecordKeys masterKey:masterKey salt:salt];
    [INKSecureStorage zeroData:plaintext];
    return record;
}

- (BOOL)saveNewMnemonic:(NSString *)mnemonic
                address:(NSString *)address
                viewKey:(NSString *)viewKey
               spendKey:(NSString *)spendKey
          restoreHeight:(uint64_t)restoreHeight
               backedUp:(BOOL)backedUp
         withPassphrase:(NSString *)passphrase {
    @synchronized(self) {
        if ([self walletExists]) return NO;
        // What a wipe has left, if it could not be finished until now. The count
        // for the old wallet must not erase this one.
        if (![self removeEverythingButTheWallet]) return NO;
        // Before the save: if the app ends right after it, the next unlock must
        // still ask whether the words are written down.
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (!backedUp) {
            [defaults setBool:YES forKey:INKBackupUnconfirmedKey];
            [defaults synchronize];
        }
        BOOL saved = [self saveMnemonic:mnemonic address:address viewKey:viewKey spendKey:spendKey
                          restoreHeight:restoreHeight withPassphrase:passphrase];
        if (!saved) [self forgetFlags];
        return saved;
    }
}

- (BOOL)saveMnemonic:(NSString *)mnemonic withPassphrase:(NSString *)passphrase {
    return [self saveMnemonic:mnemonic address:nil viewKey:nil spendKey:nil restoreHeight:0 withPassphrase:passphrase];
}

#pragma mark - Loading

// Reading takes the lock, so that a save under way on another thread is not
// taken for an interrupted one. Decrypting does not.

- (NSData *)readKeyRecord {
    @synchronized(self) {
        [self finishInterruptedSave];
        return [NSData dataWithContentsOfFile:[self currentKeyCachePath]];
    }
}

- (NSData *)readWalletRecord {
    @synchronized(self) {
        [self finishInterruptedSave];
        return [NSData dataWithContentsOfFile:[self walletPath]];
    }
}

- (NSDictionary *)loadCachedKeysWithPassphrase:(NSString *)passphrase {
    return [self keysFrom:[self open:[self readKeyRecord] as:INKRecordKeys passphrase:passphrase fixedWork:NO]];
}

- (NSString *)loadMnemonicWithPassphrase:(NSString *)passphrase {
    return [self mnemonicFrom:[self open:[self readWalletRecord] as:INKRecordWallet passphrase:passphrase fixedWork:NO]];
}

/// The contents of one file, in any format, with key derivations of its own.
/// With fixedWork, their number depends only on the record, not on whether the
/// passphrase opens it.
- (NSMutableData *)open:(NSData *)record
                     as:(INKRecordKind)kind
             passphrase:(NSString *)passphrase
              fixedWork:(BOOL)fixedWork {
    if (!record) return nil;
    NSData *salt = [INKSecureStorage saltOfRecord:record];
    if (salt) {
        NSMutableData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:passphrase salt:salt];
        NSMutableData *plaintext = [INKSecureStorage decryptRecord:record as:kind masterKey:masterKey];
        [INKSecureStorage zeroData:masterKey];
        return plaintext;
    }
    if (kind == INKRecordWallet) {
        return [INKSecureStorage decryptData:record withPassphrase:passphrase fixedWork:fixedWork];
    }
    // Issue 296: a derived passphrase, and in the first versions the passphrase itself.
    NSMutableString *derived = [INKWalletStore cachePassphraseFrom:passphrase];
    NSMutableData *plaintext = [INKSecureStorage decryptData:record withPassphrase:derived fixedWork:fixedWork];
    INKZeroString(derived);
    if (plaintext && !fixedWork) return plaintext;
    // With fixedWork in any case: a wrong passphrase would have been tried this way too.
    NSMutableData *raw = [INKSecureStorage decryptData:record withPassphrase:passphrase fixedWork:fixedWork];
    if (!plaintext) return raw;
    [INKSecureStorage zeroData:raw];
    return plaintext;
}

/// The seed words in a decrypted wallet record, which is zeroed. Whoever gets them
/// erases them with INKZeroString.
- (NSMutableString *)mnemonicFrom:(NSMutableData *)plaintext {
    if (!plaintext) return nil;
    NSMutableString *mnemonic = INKSecretString(plaintext.bytes, plaintext.length);
    [INKSecureStorage zeroData:plaintext];
    return mnemonic;
}

/// The keys in a decrypted key record, which is zeroed. Whoever gets them erases
/// them with eraseKeys:.
- (NSDictionary *)keysFrom:(NSMutableData *)plaintext {
    if (!plaintext) return nil;
    NSMutableDictionary *record = INKObjectFromJSONWithSecrets(plaintext, @[kViewKey, kSpendKey]);

    // Records saved before the height was stored have none. 0 makes a paired
    // wallet scan the whole chain: slow, but no funds are missed.
    id height = record[INKRestoreHeightKey];
    if (![height isKindOfClass:[NSNumber class]] || [height compare:@0] == NSOrderedAscending) {
        record[INKRestoreHeightKey] = @0;
    }
    return record;
}

+ (void)eraseKeys:(NSDictionary *)keys {
    for (NSString *name in @[kViewKey, kSpendKey]) {
        if ([keys[name] isKindOfClass:[NSString class]]) INKZeroString(keys[name]);
    }
}

- (BOOL)needsSavingAgain {
    @synchronized(self) {
        NSData *walletRecord = [self readWalletRecord], *keyRecord = [self readKeyRecord];
        if (!walletRecord) return NO;
        if (!keyRecord && INKFileIsPresent([self currentKeyCachePath])) return NO;
        NSData *salt = [INKSecureStorage saltOfRecord:walletRecord];
        return !salt || ![salt isEqualToData:[INKSecureStorage saltOfRecord:keyRecord]];
    }
}

- (BOOL)walletFileIsStill:(NSData *)walletFile {
    return walletFile && [[self readWalletRecord] isEqualToData:walletFile];
}

- (INKPassphraseVerdict)checkPassphrase:(NSString *)passphrase
                              countedBy:(INKBruteForceGuard *)guard
                               mnemonic:(NSMutableString **)mnemonic
                                   keys:(NSDictionary **)keys
                         keysUnreadable:(BOOL *)keysUnreadable {
    return [self checkPassphrase:passphrase countedBy:guard mnemonic:mnemonic keys:keys
                  keysUnreadable:keysUnreadable walletFile:NULL];
}

- (INKPassphraseVerdict)checkPassphrase:(NSString *)passphrase
                              countedBy:(INKBruteForceGuard *)guard
                               mnemonic:(NSMutableString **)mnemonic
                                   keys:(NSDictionary **)keys
                         keysUnreadable:(BOOL *)keysUnreadable
                             walletFile:(NSData **)walletFile {
    // One attempt at a time in the whole process, so that each one starts from
    // the result of the one before. A screen can be replaced by another while
    // its passphrase is still being checked.
    @synchronized([INKWalletStore class]) {
        NSData *walletRecord = nil, *keyRecord = nil;
        BOOL keyFilePresent = NO;
        // Both at once, so that they belong to the same save.
        @synchronized(self) {
            walletRecord = [self readWalletRecord];
            keyRecord = [self readKeyRecord];
            keyFilePresent = INKFileIsPresent([self currentKeyCachePath]);
        }
        if (keysUnreadable) *keysUnreadable = (keyFilePresent && !keyRecord);
        // Before anything is decrypted: this is not counted, so not even the
        // time it takes may depend on the passphrase.
        if (!walletRecord) return INKPassphraseNotChecked;

        // Nor may anything be decrypted before the attempt is counted.
        switch ([guard beginAttempt]) {
            case INKAttemptRecorded:    break;
            case INKAttemptNotRecorded:
                return [guard keychainFails] ? INKPassphraseKeychainFails : INKPassphraseNotRecorded;
            case INKAttemptTooSoon:     return INKPassphraseTooSoon;
            case INKAttemptWipeDue:     return INKPassphraseWrong;
        }

        // The app may be ended during the last attempt without a wipe, as the
        // passphrase may have been right. So nobody must be able to tell from
        // the time that it was wrong before that is on the disk.
        BOOL fixedWork = [guard attemptIsLast];
        NSData *walletSalt = [INKSecureStorage saltOfRecord:walletRecord];
        NSData *keySalt = [INKSecureStorage saltOfRecord:keyRecord];
        NSMutableString *seed = nil;
        NSDictionary *loadedKeys = nil;
        BOOL opened = NO;
        if (walletSalt && [walletSalt isEqualToData:keySalt]) {
            // From one save: one key derivation, and the same work whether the
            // passphrase is right or wrong.
            NSMutableData *masterKey = [INKSecureStorage deriveKeyFromPassphrase:passphrase salt:walletSalt];
            seed = [self mnemonicFrom:[INKSecureStorage decryptRecord:walletRecord as:INKRecordWallet masterKey:masterKey]];
            loadedKeys = [self keysFrom:[INKSecureStorage decryptRecord:keyRecord as:INKRecordKeys masterKey:masterKey]];
            [INKSecureStorage zeroData:masterKey];
            opened = (seed.length > 0);
        } else {
            seed = [self mnemonicFrom:[self open:walletRecord as:INKRecordWallet passphrase:passphrase fixedWork:fixedWork]];
            opened = (seed.length > 0);
            // With one file of this format, or two with different salts, the
            // files are not from one save. The keys may be those of another
            // wallet: they only tell a damaged wallet file from a wrong
            // passphrase. Two files in the older format do not show it.
            BOOL strangers = (walletSalt || keySalt);
            if (!opened || fixedWork || (keys && !strangers)) {
                loadedKeys = [self keysFrom:[self open:keyRecord as:INKRecordKeys passphrase:passphrase fixedWork:fixedWork]];
            }
            if (opened && strangers) {
                [INKWalletStore eraseKeys:loadedKeys];
                loadedKeys = nil;
            }
        }
        // What the caller is not given, it cannot erase.
        if (!opened || !mnemonic) INKZeroString(seed);
        if (!opened || !keys) [INKWalletStore eraseKeys:loadedKeys];
        if (opened) {
            [guard attemptWasCorrect];
            if (mnemonic) *mnemonic = seed;
            if (keys) *keys = loadedKeys;
            if (walletFile) *walletFile = walletRecord;
            return INKPassphraseCorrect;
        }
        if (loadedKeys) {
            [guard attemptDoesNotCount];
            return INKPassphraseCorrectButWalletDamaged;
        }
        [guard attemptWasWrong];
        return INKPassphraseWrong;
    }
}

// The wallet has not been found to be bad when it could not be read, so that
// text must not suggest a wipe: it would destroy an intact wallet.
+ (NSString *)warningForVerdict:(INKPassphraseVerdict)verdict {
    switch (verdict) {
        case INKPassphraseNotChecked:
            return @"Could not read the wallet file. Your wallet data has not been changed. "
                   @"Restart Inkan or free up space.";
        case INKPassphraseCorrectButWalletDamaged:
            // With files in the older format, a change of passphrase that was
            // not finished leaves the old passphrase in just this position.
            return @"The wallet file failed its integrity check. If you have changed your passphrase, "
                   @"try the new one. Otherwise wipe and import the 25 words again.";
        case INKPassphraseNotRecorded:
            // No more fits here either.
            return @"Not checked, as the attempt could not be recorded. Nothing has been erased. "
                   @"Free up space or restart the phone. If neither helps, the 25 words restore the wallet.";
        case INKPassphraseKeychainFails:
            // Four lines on the unlock screen of the iPhone 4, and no more fit.
            return @"The phone's Keychain does not work. Nothing has been erased. Restart the phone. "
                   @"If that does not help, the 25 words restore the wallet on another device.";
        case INKPassphraseTooSoon:
            return @"Too many attempts. Try again later.";
        case INKPassphraseCorrect:
        case INKPassphraseWrong:
            return nil;
    }
    return nil;
}

- (void)clearCachedKeys {
    @synchronized(self) {
        [self finishInterruptedSave];
        [self secureDeleteFile:[self keyCachePath]];
        [self secureDeleteFile:[self oldKeyCachePath]];
    }
}

- (BOOL)walletExists {
    return INKFileIsPresent([self walletPath]);
}

- (void)secureDeleteFile:(NSString *)path {
    [self removeFile:path];
}

- (BOOL)wipe {
    // Issue 406: @synchronized prevents wipe from running while
    // saveMnemonic:... is writing files on a background thread.
    @synchronized(self) {
        // First, so that without it whatever else is left can only be the rest
        // of a wipe that was stopped. See -finishInterruptedWipe.
        // If it cannot be removed, the key record stays with it: it holds nothing that
        // the wallet file does not, and only it shows that the passphrase of a damaged
        // wallet is right, which is needed to try again after a restart.
        return [self removeFile:[self walletPath]] && [self removeEverythingButTheWallet];
    }
}

- (BOOL)wipeIsUnfinished {
    @synchronized(self) {
        if (![self walletIsCertainlyGone]) return NO;
        for (NSString *path in [self filesBesideTheWallet]) {
            if (INKFileIsPresent(path)) return YES;
        }
        return NO;
    }
}

/// Finishes a wipe that iOS stopped after wallet.enc was gone. The counter may
/// still say that a wipe is due, and would have the next wallet erased as soon
/// as its unlock screen appears.
/// Does nothing unless wallet.enc is certainly absent. One that cannot be read
/// or looked at may be a good wallet, which this would leave without its keys.
/// Call it with the lock held, once an interrupted save has been repaired.
- (void)finishInterruptedWipe {
    if ([self walletIsCertainlyGone]) [self removeEverythingButTheWallet];
}

- (BOOL)walletIsCertainlyGone {
    // Without the directory every file in it seems to be absent.
    struct stat info;
    if (stat([self.directory fileSystemRepresentation], &info) != 0 || !S_ISDIR(info.st_mode)) return NO;
    return !INKFileIsPresent([self walletPath]);
}

/// The others that hold the seed or the keys.
- (NSArray *)filesBesideTheWallet {
    return @[[self newWalletPath], [self keyCachePath], [self oldKeyCachePath]];
}

/// YES if the files are gone.
- (BOOL)removeKeysAndLeftovers {
    BOOL gone = YES;
    for (NSString *path in [self filesBesideTheWallet]) {
        if (![self removeFile:path]) gone = NO;
    }
    return gone;
}

- (void)forgetFlags {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *flag in @[INKCakeConnectedKey, INKLastSyncedTimestampKey, INKBackupUnconfirmedKey]) {
        [defaults removeObjectForKey:flag];
    }
    [defaults synchronize];
}

/// Only once wallet.enc is certainly gone. NO if a file that holds the seed or the
/// keys is still there: then the counter and its key stay too, so that nobody gets
/// ten more tries at it.
- (BOOL)removeEverythingButTheWallet {
    if (![self removeKeysAndLeftovers]) return NO;
    [self forgetFlags];
    // The counter and its key as one: a guard that found only one of them would
    // act on that. See -[INKBruteForceGuard load].
    @synchronized([INKBruteForceGuard class]) {
        [self secureDeleteFile:[self guardPath]];
        // Left if the app was stopped while INKBruteForceGuard wrote the file
        [self secureDeleteFile:[[self guardPath] stringByAppendingString:@".tmp"]];
        [self secureDeleteFile:[[self guardPath] stringByAppendingString:@".new"]];
        // Also delete the legacy guard filename in case migration hasn't run
        [self secureDeleteFile:[self.directory stringByAppendingPathComponent:kLegacyGuardFilename]];
        // Delete the legacy device key file (migrated to Keychain by INKBruteForceGuard)
        [self secureDeleteFile:[self.directory stringByAppendingPathComponent:@".ink_dk"]];
        // Delete the Keychain device key
        [self deleteDeviceKeyFromKeychain];
    }
    return YES;
}

- (NSString *)guardPath {
    return [self.directory stringByAppendingPathComponent:kGuardFilename];
}

- (void)deleteDeviceKeyFromKeychain {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.phrontizo.inkan",
        (__bridge id)kSecAttrAccount: @"device-key"
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

- (void)migrateGuardFilename {
    NSString *oldPath = [self.directory stringByAppendingPathComponent:kLegacyGuardFilename];
    NSString *newPath = [self guardPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:oldPath] && ![fm fileExistsAtPath:newPath]) {
        [fm moveItemAtPath:oldPath toPath:newPath error:nil];
    }
}

@end
