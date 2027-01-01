// INKFreedMemory.m
#import "INKFreedMemory.h"
#include <dlfcn.h>
#include <execinfo.h>
#include <stdatomic.h>
#include <malloc/malloc.h>
#include <pthread.h>

// The system calls this, if it is set, before a block is given back and after one has
// been made or moved. <stack_logging.h> of the system's sources describes it.
typedef void (INKMallocLogger)(uint32_t type, uintptr_t zone, uintptr_t second, uintptr_t third,
                               uintptr_t result, uint32_t framesToSkip);
extern INKMallocLogger *malloc_logger;
static const uint32_t kGivenBack = 4, kMade = 2;

enum { kPart = 8, kMostParts = 8192, kMostFound = 4000, kMostFrames = 48,
       kMostMakers = 1 << 16, kMakerFrames = 24 };

// Fixed memory, because the logger must not ask for any.
static uint8_t sParts[kMostParts][kPart * 2];
static size_t sPartLengths[kMostParts];
static int sNext[kMostParts];     // the next part that begins with the same two bytes, or -1
static int sFirst[1 << 16];       // the first such part, or -1
static int sPartCount;
static void *sFrames[kMostFound][kMostFrames];
static int sFrameCounts[kMostFound];
static _Atomic int sFound;
// Who made each block: a pool gives back blocks of many makers. By the place of the
// block, so that a later block can push out an earlier one: then nobody is known.
static struct { uintptr_t block; int count; void *frames[kMakerFrames]; } sMakers[kMostMakers];
static void *sFoundMakers[kMostFound][kMakerFrames];
static int sFoundMakerCounts[kMostFound];
static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_key_t sIsLooking;  // __thread would ask for memory at its first use

static void INKAddPart(const uint8_t *bytes, size_t length) {
    if (sPartCount == kMostParts) [NSException raise:NSRangeException format:@"Too many secrets"];
    int part = sPartCount++;
    memcpy(sParts[part], bytes, length);
    sPartLengths[part] = length;
    int start = bytes[0] | bytes[1] << 8;
    sNext[part] = sFirst[start];
    sFirst[start] = part;
}

static BOOL INKHasAPart(const uint8_t *block, size_t size) {
    for (size_t at = 0; at + kPart <= size; at++) {
        for (int part = sFirst[block[at] | block[at + 1] << 8]; part >= 0; part = sNext[part]) {
            if (at + sPartLengths[part] <= size && memcmp(block + at, sParts[part], sPartLengths[part]) == 0) return YES;
        }
    }
    return NO;
}

static size_t INKMakerPlace(uintptr_t block) {
    return ((block >> 4) * 0x9E3779B97F4A7C15ull) >> 48;
}

static void INKLookAt(uint32_t type, uintptr_t zone, uintptr_t second, uintptr_t third,
                      uintptr_t result, uint32_t framesToSkip) {
    (void)zone; (void)third; (void)framesToSkip;
    if (pthread_getspecific(sIsLooking)) return;
    if (!(type & kGivenBack)) {
        if (!(type & kMade) || !result) return;
        pthread_setspecific(sIsLooking, &sIsLooking);
        void *frames[kMakerFrames];
        int count = backtrace(frames, kMakerFrames);
        pthread_mutex_lock(&sLock);
        size_t place = INKMakerPlace(result);
        sMakers[place].block = result;
        sMakers[place].count = count;
        memcpy(sMakers[place].frames, frames, sizeof(frames));
        pthread_mutex_unlock(&sLock);
        // What was there before the watch began is not the work of whoever gets it now.
        memset((void *)result, 0, malloc_size((const void *)result));
        pthread_setspecific(sIsLooking, NULL);
        return;
    }
    // For realloc, the new place, which has what the old one had.
    uintptr_t block = !(type & kMade) ? second : result != second ? result : 0;
    if (!block) return;
    pthread_setspecific(sIsLooking, &sIsLooking);
    size_t size = malloc_size((const void *)block);
    if (INKHasAPart((const uint8_t *)block, size)) {
        int found = atomic_fetch_add(&sFound, 1);
        if (found < kMostFound) {
            sFrameCounts[found] = backtrace(sFrames[found], kMostFrames);
            pthread_mutex_lock(&sLock);
            size_t place = INKMakerPlace(second);
            int count = sMakers[place].block == second ? sMakers[place].count : 0;
            memcpy(sFoundMakers[found], sMakers[place].frames, sizeof(sFoundMakers[found]));
            sFoundMakerCounts[found] = count;
            pthread_mutex_unlock(&sLock);
        }
        // So that whoever gets this memory next is not blamed for what is in it.
        if (!(type & kMade)) memset((void *)block, 0, size);
    }
    pthread_setspecific(sIsLooking, NULL);
}

/// The libraries that only do what they are told: whoever called them is the maker.
static BOOL INKIsATool(NSString *library) {
    return [@[@"CoreFoundation", @"Foundation", @"libobjc.A.dylib", @"libdispatch.dylib"] containsObject:library]
        || [library hasPrefix:@"libsystem_"] || [library hasPrefix:@"libc++"];
}

/// Libraries whose copies the app cannot reach. INKSecurityUtils.h and CLAUDE.md name
/// them: UIKit with what it draws text with and finds words with, and monero_c.
static BOOL INKIsOutOfReach(NSString *library) {
    return [@[@"UIKitCore", @"UIFoundation", @"CoreText", @"CoreNLP", @"libicucore.A.dylib",
              @"libwallet2_api_c.dylib"]
            containsObject:library];
}

static NSString *INKLibraryOf(void **frames, int count) {
    for (int i = 1; i < count; i++) { // the first is this file
        Dl_info info;
        if (!dladdr(frames[i], &info)) continue;
        NSString *library = @(strrchr(info.dli_fname, '/') + 1);
        if (!INKIsATool(library)) return library;
    }
    return @"?";
}

static NSString *INKNamesOf(void **frames, int count) {
    NSMutableArray *names = [NSMutableArray array];
    for (int i = 1; i < count; i++) {
        Dl_info info;
        if (!dladdr(frames[i], &info)) continue;
        [names addObject:[NSString stringWithFormat:@"%s`%s", strrchr(info.dli_fname, '/') + 1, info.dli_sname ?: "?"]];
    }
    return [names componentsJoinedByString:@" < "];
}

NSArray *INKFreedWith(NSArray *secrets, void (^work)(void)) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pthread_key_create(&sIsLooking, NULL); });
    sPartCount = 0;
    memset(sFirst, -1, sizeof(sFirst));
    memset(sMakers, 0, sizeof(sMakers));
    NSData *innocent = [@"assphrase" dataUsingEncoding:NSUTF8StringEncoding]; // in names of classes
    for (id secret in secrets) {
        BOOL text = [secret isKindOfClass:[NSString class]];
        NSArray *forms = text ? @[[secret dataUsingEncoding:NSUTF8StringEncoding],
                                  [secret dataUsingEncoding:NSUTF16LittleEndianStringEncoding]] : @[secret];
        for (NSData *form in forms) {
            size_t width = form == forms[0] ? 1 : 2;
            if (form.length < kPart * width) [NSException raise:NSInvalidArgumentException format:@"Too short"];
            for (size_t at = 0; at + kPart * width <= form.length; at += width) {
                NSData *part = [form subdataWithRange:NSMakeRange(at, kPart * width)];
                if ([innocent rangeOfData:part options:0 range:NSMakeRange(0, innocent.length)].length > 0) continue;
                INKAddPart(part.bytes, part.length);
            }
        }
    }
    sFound = 0;
    INKMallocLogger *before = malloc_logger;
    @autoreleasepool {
        malloc_logger = INKLookAt;
        @autoreleasepool {
            work();
        }
        malloc_logger = before;
    }
    NSMutableArray *lines = [NSMutableArray array];
    for (int i = 0; i < MIN((int)sFound, (int)kMostFound); i++) {
        NSString *maker = INKLibraryOf(sFoundMakers[i], sFoundMakerCounts[i]);
        if ([maker isEqualToString:@"?"]) maker = INKLibraryOf(sFrames[i], sFrameCounts[i]);
        if (INKIsOutOfReach(maker)) continue;
        [lines addObject:[NSString stringWithFormat:@"%@: %@, made by %@", maker,
            INKNamesOf(sFrames[i], sFrameCounts[i]), INKNamesOf(sFoundMakers[i], sFoundMakerCounts[i])]];
    }
    if (sFound > kMostFound) [lines addObject:@"and more"];
    return lines;
}
