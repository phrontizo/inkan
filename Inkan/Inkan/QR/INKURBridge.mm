//
//  INKURBridge.mm
//  Inkan
//

#import "INKURBridge.h"

// bc-ur C++ headers
#include "ur-encoder.hpp"
#include "ur-decoder.hpp"
#include "ur.hpp"

#include <set>
#include <string>
#include <strings.h>

using namespace ur;

const NSUInteger INKURMaximumParts = 5000;
const NSUInteger INKURMaximumPartsForMixtures = 50;
const NSUInteger INKURMaximumMixtures = 150;

/// The length of a part of the result, in bytes of the contents. monero_c copies
/// the rest of a part for each of its bytes, and the rest of the text for each
/// part, so neither one long part nor thousands of short ones are good.
static const size_t kResultPartLength = 1000;

typedef NS_ENUM(NSInteger, INKURPartKind) {
    INKURPartInvalid,
    INKURPartWithoutNumbers, // a code of one part
    INKURPartWithNumbers,
    INKURPartMixture, // of several parts
    INKURPartOfTooMany,
};

/// Reads the number at `at`: digits 0 to 9, and no zero in front. Leaves `at`
/// after it. A number above `limit` is limit + 1. 0 if there is none.
static uint64_t readNumber(const std::string &text, size_t &at, uint64_t limit) {
    if (at >= text.size() || text[at] == '0') return 0;
    uint64_t number = 0;
    for (; at < text.size() && text[at] >= '0' && text[at] <= '9'; at++) {
        number = number > limit ? limit + 1 : number * 10 + (uint64_t)(text[at] - '0');
    }
    return number > limit ? limit + 1 : number;
}

/// Looks at a frame's form, "ur:type/number-total/letters" or "ur:type/letters",
/// before the decoder does. The decoder also takes numbers with signs, spaces
/// and other characters around them, and skips empty places between slashes, so
/// a check that is less strict could read another total than the decoder.
/// `number` is set for a part with numbers and for a mixture.
static INKURPartKind kindOfPart(const std::string &text, uint64_t &number) {
    size_t slash = text.find('/');
    if (slash == std::string::npos || slash + 1 == text.size()) return INKURPartInvalid;
    if (slash < 4 || strncasecmp(text.c_str(), "ur:", 3) != 0) return INKURPartInvalid;
    size_t at = slash + 1, second = text.find('/', at);
    if (second == std::string::npos) return INKURPartWithoutNumbers;
    number = readNumber(text, at, UINT32_MAX);
    if (number == 0 || number > UINT32_MAX || text[at] != '-') return INKURPartInvalid;
    uint64_t total = readNumber(text, ++at, INKURMaximumParts);
    if (total == 0 || at != second) return INKURPartInvalid;
    if (second + 1 == text.size() || text.find('/', second + 1) != std::string::npos) return INKURPartInvalid;
    if (total > INKURMaximumParts) return INKURPartOfTooMany;
    if (number <= total) return INKURPartWithNumbers;
    return total > INKURMaximumPartsForMixtures ? INKURPartInvalid : INKURPartMixture;
}

@interface INKURBridge ()
{
    URDecoder _decoder;
    std::set<uint64_t> _mixtures; // the numbers of those that the decoder has taken
}
@end

@implementation INKURBridge

+ (BOOL)hasTooManyParts:(NSString *)urPart {
    const char *utf8 = [urPart UTF8String]; // NULL if it cannot be encoded
    uint64_t number = 0;
    return utf8 && kindOfPart(utf8, number) == INKURPartOfTooMany;
}

- (BOOL)receivePart:(NSString *)urPart {
    const char *utf8 = [urPart UTF8String];
    if (!utf8) return NO;
    try {
        std::string part = utf8;
        uint64_t number = 0;
        INKURPartKind kind = kindOfPart(part, number);
        if (kind == INKURPartInvalid || kind == INKURPartOfTooMany) return NO;
        if (kind != INKURPartMixture) return _decoder.receive_part(part);
        if (_mixtures.size() >= INKURMaximumMixtures && _mixtures.count(number) == 0) return NO;
        if (!_decoder.receive_part(part)) return NO;
        _mixtures.insert(number);
        return YES;
    } catch (...) {
        return NO;
    }
}

- (BOOL)isComplete {
    return _decoder.is_complete();
}

- (NSString *)resultURString {
    if (!_decoder.is_success()) return nil;
    try {
        const UR &ur = _decoder.result_ur();
        // The encoder cannot divide contents of less than ten bytes.
        if (ur.cbor().size() <= kResultPartLength) {
            return [NSString stringWithUTF8String:UREncoder::encode(ur).c_str()];
        }
        UREncoder encoder(ur, kResultPartLength);
        std::string result = encoder.next_part();
        for (size_t i = 1; i < encoder.seq_len(); i++) {
            result += '\n';
            result += encoder.next_part();
        }
        return [NSString stringWithUTF8String:result.c_str()];
    } catch (...) {
        return nil;
    }
}

- (float)progress {
    // The decoder knows no progress for a code of one part.
    return _decoder.is_complete() ? 1.0f : (float)_decoder.estimated_percent_complete();
}

@end
