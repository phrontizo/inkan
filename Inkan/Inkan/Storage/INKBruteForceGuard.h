#import <Foundation/Foundation.h>

// Whether a passphrase may be tried now. Only after INKAttemptRecorded.
typedef NS_ENUM(NSInteger, INKAttemptStart) {
    INKAttemptNotRecorded = 0,  // the counter could not be read or written
    INKAttemptTooSoon,          // the delay after the last wrong one is not over
    INKAttemptWipeDue,          // too many wrong ones already: see shouldWipe
    INKAttemptRecorded,
};

// So many wrong passphrases erase the wallet.
extern NSInteger const INKWipeThreshold;

// Counts wrong passphrases, in a file encrypted with a key from the Keychain.
//
// An attempt is counted, on the disk, before the passphrase is tried on
// anything, and taken back if it turns out not to have been wrong. How long a
// check takes can give away the result before the app knows it; whoever ends
// the app then has still used up an attempt.
//
// So an attempt may stay counted although the passphrase was right: when the app
// was stopped during the check. Such attempts cause delays, but never the wipe,
// for which the last attempt must have been found wrong.
@interface INKBruteForceGuard : NSObject

- (instancetype)initWithStoragePath:(NSString *)path;

// beginAttempt counts one attempt. If it returns INKAttemptRecorded, call one of
// the other three once the result is known. Let only one attempt in the process
// run at a time.
// Use -[INKWalletStore checkPassphrase:...], which does all that.
- (INKAttemptStart)beginAttempt;
- (void)attemptWasWrong;
- (void)attemptWasCorrect;   // forgets the earlier wrong ones too
- (void)attemptDoesNotCount; // restores what was there before

// YES during an attempt that causes a wipe if it is wrong.
- (BOOL)attemptIsLast;

// For a screen that is showing a delay while a passphrase entered on an earlier
// screen may still be being checked: the state another guard has written to the
// file since this one last read or wrote it, as a new guard.
// nil if the file has not changed, and also if it is missing, cannot be read or
// decrypted, or says that a wipe is due: the delay this guard knows of then
// stands. Use the result only while it -isUpToDate.
- (INKBruteForceGuard *)guardFromChangedFile;
// Whether the file is still as this guard last read or wrote it.
- (BOOL)isUpToDate;

// YES if there is no device key and no counter file. Wrong passphrases are then
// counted only while this guard exists: ending the app forgets them.
- (BOOL)cannotKeepCount;

// After INKAttemptNotRecorded: YES if the Keychain is the reason. There is a
// counter file, but the Keychain does not give its key, or the key is gone and it
// does not take a new one.
- (BOOL)keychainFails;

- (NSInteger)failedAttemptCount;
// How many were counted before a correct passphrase and have not been shown to the owner
// yet: wrong ones, and attempts that were interrupted. In the file too, because an
// unlock can end without a main screen that says it.
- (NSInteger)attemptsNotShown;
- (void)attemptsWereShown;
// "3 attempts remaining before wipe", or nil before the seventh wrong one.
- (NSString *)wipeWarning;
// Why there is a delay although no wrong passphrase is counted; nil otherwise.
// The counter file was there, but its key was gone from the Keychain, or did not
// open it, or the file cannot be read. The count starts from zero after an hour,
// unless the file can be read again before that.
- (NSString *)lostCountWarning;
// The delays go by the time since the phone was started, not by its clock, which
// anybody who holds it can set. After a restart the last delay starts again, once, even
// if it was over before: nobody can say how long the phone was off.
- (NSTimeInterval)requiredDelaySeconds;
- (NSTimeInterval)remainingDelaySeconds;
- (BOOL)isDelayElapsed;
- (BOOL)shouldWipe;
- (void)reset;

// For tests: earlier attempts, and clock manipulation.
- (void)recordFailedAttempt;
- (void)recordSuccessfulUnlock;
- (void)setLastAttemptTimestamp:(NSDate *)date;

@end
