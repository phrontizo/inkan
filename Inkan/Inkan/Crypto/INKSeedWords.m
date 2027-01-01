// INKSeedWords.m
#import "INKSeedWords.h"
#import "INKEnglishWords.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKSecurityUtils.h"

static const NSUInteger kWordCount = sizeof(kINKEnglishWords) / sizeof(kINKEnglishWords[0]);

typedef NS_ENUM(NSInteger, INKSeedWordMatch) { INKSeedWordNone, INKSeedWordBeginning, INKSeedWordWhole };

/// Looks up the word at `range` by binary search. Reads it where it is: a copy
/// would leave a piece of the seed in memory.
static INKSeedWordMatch INKMatchSeedWord(NSString *text, NSRange range) {
    NSUInteger low = 0, high = kWordCount;
    while (low < high) {
        NSUInteger middle = (low + high) / 2;
        const char *word = kINKEnglishWords[middle];
        NSUInteger i = 0;
        unichar typed = 0;
        for (; i < range.length; i++) {
            typed = [text characterAtIndex:range.location + i];
            if (typed >= 'A' && typed <= 'Z') typed += 'a' - 'A';
            // Also at the end of a shorter word. A NUL in pasted text equals that
            // end, and must not lead past it.
            if (typed == 0 || typed != (unichar)word[i]) break;
        }
        if (i == range.length) return word[i] == '\0' ? INKSeedWordWhole : INKSeedWordBeginning;
        if (typed > (unichar)word[i]) low = middle + 1;
        else high = middle;
    }
    return INKSeedWordNone;
}

/// Copies the words into `out`, which has room for all of `text`, with a space between
/// them, and returns the number of characters. Reads the text where it is.
static NSUInteger INKCopyWords(NSString *text, unichar *out) {
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger used = 0;
    BOOL inWord = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL space = [spaces characterIsMember:c];
        if (!space) {
            if (!inWord && used > 0) out[used++] = ' ';
            out[used++] = c;
        }
        inWord = !space;
    }
    return used;
}

/// In one step, as a string that grows leaves its contents behind.
static NSMutableString *INKStringOf(const unichar *characters, NSUInteger length) {
    CFMutableStringRef string = CFStringCreateMutable(NULL, 0);
    CFStringAppendCharacters(string, characters, (CFIndex)length);
    return CFBridgingRelease(string);
}

NSArray *INKWordsOfSeed(NSString *text) {
    NSMutableArray *words = [NSMutableArray array];
    NSMutableData *buffer = [NSMutableData dataWithLength:text.length * sizeof(unichar)];
    unichar *characters = buffer.mutableBytes;
    NSUInteger used = INKCopyWords(text, characters);
    for (NSUInteger start = 0, end; start < used; start = end + 1) {
        for (end = start; end < used && characters[end] != ' '; end++) {}
        [words addObject:INKStringOf(characters + start, end - start)];
    }
    INKZeroBytes(characters, buffer.length);
    return words;
}

NSMutableString *INKSeedWithSingleSpaces(NSString *text, NSUInteger *count) {
    NSMutableData *buffer = [NSMutableData dataWithLength:text.length * sizeof(unichar)];
    unichar *characters = buffer.mutableBytes;
    NSUInteger used = INKCopyWords(text, characters);
    *count = used > 0;
    for (NSUInteger i = 0; i < used; i++) *count += characters[i] == ' ';
    NSMutableString *seed = INKStringOf(characters, used);
    INKZeroBytes(characters, buffer.length);
    return seed;
}

static void INKSetLook(NSTextStorage *text, NSRange range, UIColor *colour, BOOL underlined) {
    NSRange same;
    id current = [text attribute:NSForegroundColorAttributeName atIndex:range.location
           longestEffectiveRange:&same inRange:range];
    if (!NSEqualRanges(same, range) || ![colour isEqual:current]) {
        [text addAttribute:NSForegroundColorAttributeName value:colour range:range];
    }
    current = [text attribute:NSUnderlineStyleAttributeName atIndex:range.location
        longestEffectiveRange:&same inRange:range];
    if (NSEqualRanges(same, range) && ([current integerValue] != 0) == underlined) return;
    if (underlined) {
        [text addAttribute:NSUnderlineStyleAttributeName value:@(NSUnderlineStyleSingle) range:range];
    } else {
        [text removeAttribute:NSUnderlineStyleAttributeName range:range];
    }
}

void INKColourSeedWords(NSTextStorage *text, NSUInteger cursor) {
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *string = text.string;
    NSUInteger length = string.length;
    [text beginEditing];
    for (NSUInteger start = 0, end; start < length; start = end) {
        BOOL space = [spaces characterIsMember:[string characterAtIndex:start]];
        for (end = start + 1; end < length; end++) {
            if ([spaces characterIsMember:[string characterAtIndex:end]] != space) break;
        }
        NSRange range = NSMakeRange(start, end - start);
        INKSeedWordMatch match = space ? INKSeedWordNone : INKMatchSeedWord(string, range);
        BOOL beingTyped = cursor > start && cursor <= end;
        if (space || (match == INKSeedWordBeginning && beingTyped)) {
            INKSetLook(text, range, [INKTheme textColor], NO);
        } else if (match == INKSeedWordWhole) {
            INKSetLook(text, range, [INKTheme validWordColor], NO);
        } else {
            INKSetLook(text, range, [INKTheme invalidWordColor], YES);
        }
    }
    [text endEditing];
}
