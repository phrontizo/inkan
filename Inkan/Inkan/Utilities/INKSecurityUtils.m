// INKSecurityUtils.m — Shared security helpers for Inkan
#import "INKSecurityUtils.h"
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

void INKZeroString(NSString *str) {
    if (!str || str.length == 0) return;

    if ([str isKindOfClass:[NSMutableString class]]) {
        // A string that cannot be changed may be of that class too: with toll-free
        // bridging only the attempt shows it.
        @try {
            NSMutableString *ms = (NSMutableString *)str;
            NSUInteger len = ms.length;
            // Characters of 8 bits each, whatever the string has. Foundation then writes
            // them over the old ones. Wider ones would not fit into a string of 8-bit
            // characters: it would get a new buffer, and the old one would be given back
            // with the secret in it.
            NSString *zeros = [[NSString alloc] initWithData:[NSMutableData dataWithLength:len]
                                                    encoding:NSASCIIStringEncoding];
            [ms replaceCharactersInRange:NSMakeRange(0, len) withString:zeros];
            [ms setString:@""];
        }
        @catch (NSException *e) {
            (void)e;
        }
    }
}

void INKZeroBytes(void *bytes, NSUInteger length) {
    volatile uint8_t *p = bytes;
    for (NSUInteger i = 0; i < length; i++) {
        p[i] = 0;
    }
}

void INKZeroCString(char *cstr) {
    if (cstr) INKZeroBytes(cstr, strlen(cstr));
}

NSMutableString *INKSecretString(const void *utf8, NSUInteger length) {
    char *text = calloc(length + 1, 1); // CFStringAppendCString needs the NUL
    if (!text) return nil;
    if (length > 0) memcpy(text, utf8, length);
    BOOL ascii = YES;
    for (const char *c = text; *c; c++) {
        if (*c & 0x80) ascii = NO;
    }
    // Room for all of it at once, and ASCII goes there without a stop.
    CFMutableStringRef string = CFStringCreateMutable(NULL, 0);
    CFStringAppendCString(string, text, ascii ? kCFStringEncodingASCII : kCFStringEncodingUTF8);
    BOOL failed = text[0] != '\0' && CFStringGetLength(string) == 0;
    INKZeroBytes(text, length);
    free(text);
    NSMutableString *result = CFBridgingRelease(string);
    return failed ? nil : result;
}

NSMutableData *INKSecretBytes(NSString *string, BOOL terminated) {
    NSUInteger length = [string lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (!string || (length == 0 && string.length > 0)) return nil;
    // In its final size: data that grows leaves its contents behind.
    NSMutableData *bytes = [NSMutableData dataWithLength:length + (terminated ? 1 : 0)];
    [string getBytes:bytes.mutableBytes maxLength:length usedLength:NULL encoding:NSUTF8StringEncoding
             options:0 range:NSMakeRange(0, string.length) remainingRange:NULL];
    return bytes;
}

#pragma mark - Secrets in JSON

// A key as monero_c gives it. Only such strings are kept from NSJSONSerialization: they
// need no escaping, and all have the same length. The files must stay in its format, so
// it still writes and reads everything else, and there is no parser of our own.
static const NSUInteger kSecretDigits = 64;

static BOOL INKIsHexDigit(unichar c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static BOOL INKIsKey(id value) {
    if (![value isKindOfClass:[NSString class]] || [value length] != kSecretDigits) return NO;
    for (NSUInteger i = 0; i < kSecretDigits; i++) {
        if (!INKIsHexDigit([value characterAtIndex:i])) return NO;
    }
    return YES;
}

/// Stands for the secret with this number: 64 times a letter that is no digit.
static NSString *INKPlaceholder(NSUInteger number) {
    NSString *letter = [NSString stringWithFormat:@"%c", (char)('k' + number)];
    return [@"" stringByPaddingToLength:kSecretDigits withString:letter startingAtIndex:0];
}

NSMutableData *INKJSONWithSecrets(NSDictionary *object, NSArray *names, NSJSONWritingOptions options) {
    NSMutableDictionary *harmless = [object mutableCopy];
    for (NSUInteger i = 0; i < names.count; i++) {
        if (INKIsKey(object[names[i]])) harmless[names[i]] = INKPlaceholder(i);
    }
    NSMutableData *json = [[NSJSONSerialization dataWithJSONObject:harmless options:options error:nil] mutableCopy];
    for (NSUInteger i = 0; json && i < names.count; i++) {
        NSString *secret = object[names[i]];
        if (!INKIsKey(secret)) continue;
        NSRange place = [json rangeOfData:[INKPlaceholder(i) dataUsingEncoding:NSASCIIStringEncoding]
                                  options:0 range:NSMakeRange(0, json.length)];
        if (place.location == NSNotFound) {
            INKZeroBytes(json.mutableBytes, json.length);
            return nil;
        }
        [secret getBytes:(char *)json.mutableBytes + place.location maxLength:kSecretDigits usedLength:NULL
                encoding:NSASCIIStringEncoding options:0 range:NSMakeRange(0, kSecretDigits) remainingRange:NULL];
    }
    return json;
}

NSMutableDictionary *INKObjectFromJSONWithSecrets(NSMutableData *json, NSArray *names) {
    char *bytes = json.mutableBytes;
    NSMutableDictionary *secrets = [NSMutableDictionary dictionary], *places = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < names.count; i++) {
        NSData *start = [[NSString stringWithFormat:@"\"%@\":\"", names[i]] dataUsingEncoding:NSUTF8StringEncoding];
        NSRange found = [json rangeOfData:start options:0 range:NSMakeRange(0, json.length)];
        if (found.location == NSNotFound || json.length - NSMaxRange(found) <= kSecretDigits) continue;
        char *digits = bytes + NSMaxRange(found);
        NSUInteger count = 0;
        while (count < kSecretDigits && INKIsHexDigit((unsigned char)digits[count])) count++;
        if (count < kSecretDigits || digits[kSecretDigits] != '"') continue;
        secrets[names[i]] = INKSecretString(digits, kSecretDigits);
        places[names[i]] = @(NSMaxRange(found));
        memset(digits, [INKPlaceholder(i) characterAtIndex:0], kSecretDigits);
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    NSMutableDictionary *object = [parsed isKindOfClass:[NSDictionary class]] ? [parsed mutableCopy] : nil;
    for (NSUInteger i = 0; object && i < names.count; i++) {
        if (!secrets[names[i]] || [object[names[i]] isEqual:INKPlaceholder(i)]) continue;
        // Found inside another value, so not what was looked for. No file of the app is
        // like that. Everything goes back, and is read as it was.
        for (NSString *name in places) {
            [secrets[name] getBytes:bytes + [places[name] unsignedIntegerValue] maxLength:kSecretDigits usedLength:NULL
                           encoding:NSASCIIStringEncoding options:0 range:NSMakeRange(0, kSecretDigits)
                     remainingRange:NULL];
            INKZeroString(secrets[name]);
        }
        [secrets removeAllObjects];
        object = [[NSJSONSerialization JSONObjectWithData:json options:0 error:nil] mutableCopy];
    }
    INKZeroBytes(bytes, json.length);
    for (NSString *name in names) {
        if (!object) {
            INKZeroString(secrets[name]);
        } else if (secrets[name]) {
            object[name] = secrets[name];
        } else if ([object[name] isKindOfClass:[NSString class]]) {
            object[name] = [object[name] mutableCopy];
        }
    }
    return object;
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

void INKProtectFile(NSString *path) {
    struct stat info;
    if (lstat([path fileSystemRepresentation], &info) != 0 || !S_ISREG(info.st_mode)) return;
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *current = [files attributesOfItemAtPath:path error:nil][NSFileProtectionKey];
    if (!current || [current isEqualToString:NSFileProtectionNone]) {
        [files setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication}
                ofItemAtPath:path error:nil];
    }
    [[NSURL fileURLWithPath:path isDirectory:NO] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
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
