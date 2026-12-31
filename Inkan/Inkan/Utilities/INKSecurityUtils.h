// INKSecurityUtils.h — Shared security helpers for Inkan
#import <Foundation/Foundation.h>

/// Zero the backing bytes of an NSMutableString in-place by overwriting every
/// character with U+0000 via the public replaceCharactersInRange: API, then
/// setting the length to zero. Immutable NSString instances cannot be zeroed
/// safely -- callers should use mutableCopy before passing secrets.
void INKZeroString(NSString *str);

/// Zero a NUL-terminated C string in place, byte by byte through a volatile
/// pointer so the stores are not optimised away, over strlen(cstr) bytes.
/// Use on secrets returned by monero_c before releasing them. No-op on NULL.
void INKZeroCString(char *cstr);

/// NO only if there is certainly nothing at `path`. A file that cannot be looked
/// at counts as present: only a certain absence may be acted on.
BOOL INKFileIsPresent(NSString *path);

/// Write all of `data` to `fd` and flush it to the disk, through the drive's own
/// cache where that is supported. NO if either fails.
BOOL INKWriteAndFlush(int fd, NSData *data);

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
