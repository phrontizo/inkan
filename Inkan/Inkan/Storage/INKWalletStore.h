#import <Foundation/Foundation.h>

@class INKBruteForceGuard;

// Shared NSUserDefaults keys — defined once to avoid duplication
extern NSString * const INKLastSyncedTimestampKey;
extern NSString * const INKCakeConnectedKey;
/// Set from the saving of a new wallet until the user confirms the backup.
extern NSString * const INKBackupUnconfirmedKey;

// Key of the restore height in the dictionary from loadCachedKeysWithPassphrase:.
// The value is always an NSNumber there.
extern NSString * const INKRestoreHeightKey;

// What an entered passphrase turned out to be. Only INKPassphraseWrong is a
// wrong guess, which counts towards erasing the wallet.
typedef NS_ENUM(NSInteger, INKPassphraseVerdict) {
    INKPassphraseWrong = 0,
    INKPassphraseCorrect,
    // The wallet file is missing or could not be read. The passphrase was not
    // tried on anything, so there is nothing to count and nothing to learn.
    INKPassphraseNotChecked,
    // The passphrase opens the key record but not the wallet file, which has
    // therefore been altered. Not counting it gives nothing away: whoever
    // knows it can already open the key record, which holds the spend key.
    INKPassphraseCorrectButWalletDamaged,
    // The attempt could not be counted, so the passphrase was not tried.
    INKPassphraseNotRecorded,
    // The delay after earlier wrong ones is not over; the passphrase was not
    // tried.
    INKPassphraseTooSoon,
    // As INKPassphraseNotRecorded, and the reason is the Keychain, not the disk:
    // it does not give the key of the counter, or does not take a new one.
    INKPassphraseKeychainFails,
};

@interface INKWalletStore : NSObject

// Repairs a save that was stopped, and finishes a wipe that was stopped once
// there is certainly no wallet left.
- (instancetype)initWithDirectory:(NSString *)directory;

// Save mnemonic + all derived keys (encrypted with passphrase).
// restoreHeight is the block a paired wallet starts scanning from. It is part
// of the encrypted key record, so a caller that saves a loaded wallet again
// must pass the loaded height back. It is not saved when a key is nil.
// Returns YES when the new wallet has replaced the previous one, which then no
// longer opens. Returns NO if anything fails: then the previous wallet, with its
// keys, still opens with its own passphrase. If the app is stopped during a
// save, one of the two is the case, and the next store or load removes what the
// save left. Refuses a missing or empty mnemonic.
- (BOOL)saveMnemonic:(NSString *)mnemonic
             address:(NSString *)address
             viewKey:(NSString *)viewKey
            spendKey:(NSString *)spendKey
       restoreHeight:(uint64_t)restoreHeight
      withPassphrase:(NSString *)passphrase;

// Legacy save (mnemonic only, no cached keys)
// Returns YES on success, NO if any write fails.
- (BOOL)saveMnemonic:(NSString *)mnemonic withPassphrase:(NSString *)passphrase;

// Load cached keys (address, viewKey, spendKey) and the restore height
// (INKRestoreHeightKey; 0 if the record was saved without one).
- (NSDictionary *)loadCachedKeysWithPassphrase:(NSString *)passphrase;

// Load the mnemonic (for backup display or full wallet creation)
- (NSString *)loadMnemonicWithPassphrase:(NSString *)passphrase;

// The one decision about an entered passphrase, for every screen that asks for
// it. It also does the counting: `guard` has recorded the attempt on the disk
// before anything is decrypted, and has the result when this returns. All that
// is left to the caller is to erase the wallet if [guard shouldWipe].
// *mnemonic is set only for INKPassphraseCorrect. *keys is nil if the key record
// is not from the same save as the wallet file, as far as that can be told. Pass
// NULL if the keys are not needed: with files in the older format that
// saves a key derivation. Two files from one save of this version need only one
// in any case. *keysUnreadable tells a key record that is there but could not be
// read from one that is missing or does not decrypt. Slow, and waits for a check
// on another thread to end: call it on a background thread.
- (INKPassphraseVerdict)checkPassphrase:(NSString *)passphrase
                              countedBy:(INKBruteForceGuard *)guard
                               mnemonic:(NSString **)mnemonic
                                   keys:(NSDictionary **)keys
                         keysUnreadable:(BOOL *)keysUnreadable;

// The same. *walletFile is set only for INKPassphraseCorrect: the encrypted
// wallet file that the passphrase opened, for walletFileIsStill:.
- (INKPassphraseVerdict)checkPassphrase:(NSString *)passphrase
                              countedBy:(INKBruteForceGuard *)guard
                               mnemonic:(NSString **)mnemonic
                                   keys:(NSDictionary **)keys
                         keysUnreadable:(BOOL *)keysUnreadable
                             walletFile:(NSData **)walletFile;

// NO if the wallet has been saved or erased since a check returned walletFile,
// or cannot be read. No two saves write the same file, not even of the same
// wallet with the same passphrase. Whoever saves an opened wallet again asks
// this first, and does both while holding the store's lock, @synchronized(store).
- (BOOL)walletFileIsStill:(NSData *)walletFile;

// What to tell the user about a verdict that is neither correct nor wrong; nil
// for those two.
+ (NSString *)warningForVerdict:(INKPassphraseVerdict)verdict;

// YES if a save of the opened wallet would make the next unlock faster: the two
// files are not from one save in the present format. NO if there is no wallet, or
// if one of the files cannot be read and must not be replaced.
- (BOOL)needsSavingAgain;

- (BOOL)walletExists;
- (void)clearCachedKeys;
- (void)wipe;

/// Path to the brute-force guard file (for INKBruteForceGuard initialisation).
- (NSString *)guardPath;

@end
