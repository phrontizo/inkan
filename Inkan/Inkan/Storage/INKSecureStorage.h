#import <Foundation/Foundation.h>

@interface INKSecureStorage : NSObject

// PBKDF2 key derivation — returns 32-byte master key.
// Sub-keys for encryption and HMAC are derived internally via HMAC domain separation:
//   encKey = HMAC-SHA256(masterKey, "encryption")
//   macKey = HMAC-SHA256(masterKey, "authentication")
+ (NSMutableData *)deriveKeyFromPassphrase:(NSString *)passphrase salt:(NSData *)salt;

// Decrypt and verify HMAC. This reads wallet files in the older file format, which
// have a salt each. Nothing writes these formats now, but they must stay readable.
// Format: [4-byte magic "INK\x01"][16-byte salt][16-byte IV][32-byte HMAC][ciphertext],
// AES-256-CBC, encrypt-then-MAC. The oldest files have no magic.
// Returns nil if HMAC verification fails (wrong passphrase or tampered data).
// Returns NSMutableData * so callers can call [INKSecureStorage zeroData:] on it
// after use to prevent plaintext from persisting on the heap. No cast required.
+ (NSMutableData *)decryptData:(NSData *)encrypted withPassphrase:(NSString *)passphrase;

// The same. With fixedWork, a right passphrase needs as many key derivations as
// a wrong one, so that the time taken does not tell them apart.
+ (NSMutableData *)decryptData:(NSData *)encrypted
                withPassphrase:(NSString *)passphrase
                     fixedWork:(BOOL)fixedWork;

// Encryption with a key of 32 random bytes, as text, not a passphrase. Nobody
// can guess such a key, so the master key is HMAC-SHA256(deviceKey, salt), which
// takes no time, and not PBKDF2, which takes seconds on the iPhone 4. Never use
// these with anything a person has chosen.
// The format is that above with the mark "INK\x02"; data with another one is not decrypted.
+ (NSData *)encryptData:(NSData *)plaintext withDeviceKey:(NSString *)deviceKey;
+ (NSMutableData *)decryptData:(NSData *)encrypted withDeviceKey:(NSString *)deviceKey;

// The two files of a save. They share a random salt, so that one key derivation
// opens both. Each file has an encryption key and a MAC key of its own:
//   master = PBKDF2(passphrase, salt)
//   key    = HMAC-SHA256(master, "inkan v3 <wallet or keys> <encryption or authentication>")
// Format: "INK\x03", salt (16), IV (16), HMAC (32), ciphertext. The HMAC covers
// everything else in the file.
typedef NS_ENUM(NSInteger, INKRecordKind) {
    INKRecordWallet, // wallet.enc
    INKRecordKeys,   // keys.enc
};

+ (NSMutableData *)randomSalt;
// masterKey is deriveKeyFromPassphrase:salt: with this salt. The caller zeroes it.
+ (NSData *)encryptData:(NSData *)plaintext
                     as:(INKRecordKind)kind
              masterKey:(NSData *)masterKey
                   salt:(NSData *)salt;
// nil for data in another format, of another kind, or that has been altered.
+ (NSMutableData *)decryptRecord:(NSData *)record as:(INKRecordKind)kind masterKey:(NSData *)masterKey;
// nil for data in another format. Not secret, and not yet authenticated.
+ (NSData *)saltOfRecord:(NSData *)record;

// Zero sensitive data in memory (uses volatile write to prevent compiler optimisation)
+ (void)zeroData:(NSMutableData *)data;

// Constant-time comparison: returns YES iff a and b have the same length and
// the same bytes. Must not short-circuit on length mismatch (timing oracle).
+ (BOOL)constantTimeCompare:(NSData *)a with:(NSData *)b;

@end
