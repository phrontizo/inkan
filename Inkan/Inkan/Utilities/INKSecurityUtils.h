// INKSecurityUtils.h — Shared security helpers for Inkan
#import <Foundation/Foundation.h>

// How the app keeps the seed, the secret keys and the passphrases out of memory that it
// gives back: iOS 7 does not clear such memory. Each secret is in a mutable string or in
// mutable data, made with the functions below and overwritten by whoever has it last.
//
// Do not use these on a secret, as each leaves a copy that nobody can overwrite:
// dataUsingEncoding:, UTF8String, initWithData:encoding:, stringWithUTF8String:, copy,
// subdataWithRange:, componentsJoinedByString:, a string or data that grows piece by
// piece, and NSJSONSerialization. mutableCopy leaves none.
//
// Out of reach, because the copies are not the app's:
// - UIKit: what is typed, pasted or shown, in its text fields, text views and labels and
//   in what it draws them with, and the pictures of it;
// - the pairing code: a picture with the view key in it, and what Core Image keeps of it;
// - monero_c: the copies that it makes of the seed and the keys it is given or asked for;
// - NSJSONSerialization, only for a key that is not 64 hexadecimal digits. monero_c
//   makes no other.
// INKFreedMemoryTests looks at each block of memory as it is given back.

/// Overwrites the characters of a mutable string where they are in memory, then empties
/// it. Does nothing to a string that cannot be changed, so hold secrets in mutable ones.
void INKZeroString(NSString *str);

/// A string that INKZeroString can overwrite, from `length` bytes of UTF-8. No other
/// copy is made. It ends at the first NUL, as monero_c would end it. nil if this is not
/// UTF-8.
NSMutableString *INKSecretString(const void *utf8, NSUInteger length);

/// The UTF-8 bytes of `string`, with a NUL after them if `terminated`, in memory that the
/// caller zeroes. No other copy is made. nil if they cannot be had, as for half a
/// surrogate pair.
NSMutableData *INKSecretBytes(NSString *string, BOOL terminated);

/// JSON as NSJSONSerialization writes it, but the strings under `names` are filled in
/// afterwards, so that it never has them. The caller zeroes the data. nil if it fails.
NSMutableData *INKJSONWithSecrets(NSDictionary *object, NSArray *names, NSJSONWritingOptions options);

/// The reverse: the strings under `names` are taken out before NSJSONSerialization reads
/// the rest, and are ones that INKZeroString can overwrite. Zeroes `json`. nil if it is
/// not the JSON of a dictionary.
NSMutableDictionary *INKObjectFromJSONWithSecrets(NSMutableData *json, NSArray *names);

/// Overwrites `length` bytes, byte by byte through a volatile pointer so that the stores
/// are not optimised away.
void INKZeroBytes(void *bytes, NSUInteger length);

/// Zero a NUL-terminated C string in place, over strlen(cstr) bytes.
/// Use on secrets returned by monero_c before releasing them. No-op on NULL.
void INKZeroCString(char *cstr);

/// NO only if there is certainly nothing at `path`. A file that cannot be looked
/// at counts as present: only a certain absence may be acted on.
BOOL INKFileIsPresent(NSString *path);

/// Write all of `data` to `fd` and flush it to the disk, through the drive's own
/// cache where that is supported. NO if either fails.
BOOL INKWriteAndFlush(int fd, NSData *data);

/// Ask iOS to bind a file to the phone's passcode and to leave it out of iTunes and
/// iCloud backups. A file that is not a regular one, or is protected more strictly
/// already, keeps its class. Only a second barrier: it says nothing if it fails.
///
/// The class is NSFileProtectionCompleteUntilFirstUserAuthentication. After a restart
/// the file cannot be read until the passcode has been entered once, so not by
/// starting other software on the phone. It stays readable when the phone locks
/// during a save or an unlock.
void INKProtectFile(NSString *path);

/// Flush a directory, so that a file created, renamed or removed in it stays so.
void INKFlushDirectory(NSString *path);

/// Securely delete a file by overwriting its contents with random bytes before
/// unlinking.  Uses SecRandomCopyBytes for the random data and falls back to
/// arc4random_buf if the system RNG fails.  The file is always unlinked at the
/// end, even if overwriting fails.
///
/// @param path  Filesystem path of the file to delete.
/// @param error On failure, set to an NSError describing the first error
///              encountered (overwrite failure, unlink failure, etc.).
/// @return YES if the file was fully overwritten and removed; NO otherwise.
///         A missing file is not an error — returns YES.
BOOL INKSecureDeleteFileAtPath(NSString *path, NSError **error);
