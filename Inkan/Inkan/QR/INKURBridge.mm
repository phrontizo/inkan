//
//  INKURBridge.mm
//  Inkan
//
//  Objective-C++ implementation bridging bc-ur C++ library.
//

#import "INKURBridge.h"

// bc-ur C++ headers
#include "ur-encoder.hpp"
#include "ur-decoder.hpp"
#include "ur.hpp"
#include "bytewords.hpp"

#include <string>
#include <vector>

using namespace ur;

// Helper: parse a UR string "ur:type/payload" into a UR object
static UR parseURString(const std::string &urString) {
    // UR format: "ur:type/payload" where payload is Bytewords-encoded CBOR
    // For multi-part: "ur:type/seq-num-total/payload"
    // The URDecoder handles multi-part parsing, but for encoding we need
    // to extract the type and CBOR data.

    // Find the type
    size_t colonPos = urString.find(':');
    if (colonPos == std::string::npos) {
        return UR("bytes", {});
    }
    std::string afterScheme = urString.substr(colonPos + 1);
    size_t slashPos = afterScheme.find('/');
    if (slashPos == std::string::npos) {
        return UR("bytes", {});
    }
    std::string type = afterScheme.substr(0, slashPos);
    std::string payload = afterScheme.substr(slashPos + 1);

    // Decode Bytewords payload to get CBOR bytes
    auto cbor = Bytewords::decode(Bytewords::style::minimal, payload);
    return UR(type, cbor);
}

@interface INKURBridge ()
{
    URDecoder *_decoder;
}
@end

@implementation INKURBridge

+ (NSArray *)splitURString:(NSString *)urString maxFragmentLength:(NSUInteger)maxLength {
    if (!urString || urString.length == 0) return @[];

    const char *utf8 = [urString UTF8String]; // NULL if it cannot be encoded
    if (!utf8) return @[urString];
    std::string str = utf8;

    // If this is already a short UR that fits in one QR, return as-is
    if (str.length() <= maxLength + 20) {
        return @[urString];
    }

    try {
        UR ur = parseURString(str);
        UREncoder encoder(ur, (size_t)maxLength);

        NSMutableArray *parts = [NSMutableArray array];
        size_t seqLen = encoder.seq_len();
        // Generate 3x parts for fountain code redundancy
        size_t totalParts = seqLen * 3;
        for (size_t i = 0; i < totalParts; i++) {
            std::string part = encoder.next_part();
            [parts addObject:[NSString stringWithUTF8String:part.c_str()]];
        }
        return parts;
    } catch (...) {
        // If parsing fails, return the original string as single frame
        return @[urString];
    }
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _decoder = new URDecoder();
    }
    return self;
}

- (BOOL)receivePart:(NSString *)urPart {
    if (!_decoder || !urPart) return NO;
    const char *utf8 = [urPart UTF8String]; // NULL if it cannot be encoded
    if (!utf8) return NO;
    try {
        std::string part = utf8;
        return _decoder->receive_part(part);
    } catch (...) {
        return NO;
    }
}

- (BOOL)isComplete {
    if (!_decoder) return NO;
    return _decoder->is_complete();
}

- (NSString *)resultURString {
    if (!_decoder || !_decoder->is_complete()) return nil;
    try {
        if (!_decoder->is_success()) return nil;
        UR ur = _decoder->result_ur();

        // Encode back to UR string: "ur:type/bytewords"
        std::string type = ur.type();
        auto cbor = ur.cbor();
        std::string payload = Bytewords::encode(Bytewords::style::minimal, cbor);
        std::string result = "ur:" + type + "/" + payload;
        return [NSString stringWithUTF8String:result.c_str()];
    } catch (...) {
        return nil;
    }
}

- (float)progress {
    if (!_decoder) return 0.0f;
    return (float)_decoder->estimated_percent_complete();
}

- (void)dealloc {
    delete _decoder;
    _decoder = nullptr;
}

@end
