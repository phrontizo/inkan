// INKSecurityUtils.m — Shared security helpers for Inkan
#import "INKSecurityUtils.h"
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

// Zero the backing bytes of an NSMutableString in-place by overwriting every
// character with U+0000 via the public replaceCharactersInRange: API, then
// setting the length to zero. Immutable NSString instances cannot be zeroed
// safely — callers should use mutableCopy before passing secrets. We use
// @try/@catch because toll-free bridged CFString objects may pass
// isKindOfClass:[NSMutableString class] yet still be immutable at the CF layer.
void INKZeroString(NSString *str) {
    if (!str || str.length == 0) return;

    if ([str isKindOfClass:[NSMutableString class]]) {
        @try {
            NSMutableString *ms = (NSMutableString *)str;
            NSUInteger len = ms.length;
            NSMutableData *zeros = [NSMutableData dataWithLength:len * sizeof(unichar)];
            NSString *zeroStr = [[NSString alloc] initWithCharactersNoCopy:
                (unichar *)zeros.mutableBytes length:len freeWhenDone:NO];
            [ms replaceCharactersInRange:NSMakeRange(0, len) withString:zeroStr];
            [ms setString:@""];
        }
        @catch (NSException *e) {
            // Immutable CF string masquerading as NSMutableString — ignore.
            (void)e;
        }
    }
}

void INKZeroCString(char *cstr) {
    if (!cstr) return;
    size_t len = strlen(cstr);
    volatile char *p = cstr;
    for (size_t i = 0; i < len; i++) {
        p[i] = 0;
    }
}

BOOL INKFileIsPresent(NSString *path) {
    struct stat info;
    return lstat([path fileSystemRepresentation], &info) == 0 || errno != ENOENT;
}

BOOL INKWriteAndFlush(int fd, NSData *data) {
    const uint8_t *bytes = data.bytes;
    size_t left = data.length;
    while (left > 0) {
        ssize_t written = write(fd, bytes, left);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return NO;
        bytes += written;
        left -= (size_t)written;
    }
    // F_FULLFSYNC also empties the drive's own cache, where it is supported.
    return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0;
}

void INKFlushDirectory(NSString *path) {
    int fd = open([path fileSystemRepresentation], O_RDONLY);
    if (fd < 0) return;
    fsync(fd);
    close(fd);
}

static NSString *const kSecureDeleteDomain = @"com.phrontizo.inkan.securedelete";

BOOL INKSecureDeleteFileAtPath(NSString *path, NSError **error) {
    if (!path) return YES;

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) return YES;

    BOOL overwriteOK = YES;

    // Read the file size via attributes (matches INKWallet.m approach, avoids
    // loading the entire file into memory for large files).
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    unsigned long long fileSize = [attrs[NSFileSize] unsignedLongLongValue];

    if (fileSize > 0) {
        NSMutableData *random = [NSMutableData dataWithLength:(NSUInteger)fileSize];
        if (SecRandomCopyBytes(kSecRandomDefault, random.length, random.mutableBytes) != errSecSuccess) {
            // Fallback: arc4random_buf is always available and never fails
            arc4random_buf(random.mutableBytes, random.length);
        }
        int fd = open([path fileSystemRepresentation], O_WRONLY);
        if (fd >= 0) {
            ssize_t written = write(fd, [random bytes], [random length]);
            if (written < 0 || (size_t)written < [random length]) {
                // Retry once — best-effort secure overwrite
                lseek(fd, 0, SEEK_SET);
                written = write(fd, [random bytes], [random length]);
                if (written < 0 || (size_t)written < [random length]) {
                    overwriteOK = NO;
                    if (error) {
                        *error = [NSError errorWithDomain:kSecureDeleteDomain
                                                     code:1
                                                 userInfo:@{NSLocalizedDescriptionKey:
                                    [NSString stringWithFormat:
                                        @"secure-delete overwrite incomplete for %@", path]}];
                    }
                }
            }
            fsync(fd);
            close(fd);
        } else {
            overwriteOK = NO;
            if (error) {
                *error = [NSError errorWithDomain:kSecureDeleteDomain
                                             code:2
                                         userInfo:@{NSLocalizedDescriptionKey:
                                [NSString stringWithFormat:
                                    @"secure-delete could not open %@ for writing", path]}];
            }
        }
    }

    NSError *removeError = nil;
    if (![fm removeItemAtPath:path error:&removeError]) {
        if (error && !*error) {
            *error = removeError;
        }
        return NO;
    }
    return overwriteOK;
}
