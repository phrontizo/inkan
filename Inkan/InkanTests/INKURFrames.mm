// INKURFrames.mm
#import "INKURFrames.h"

#include "bytewords.hpp"
#include "fountain-utils.hpp"
#include "ur-decoder.hpp"
#include "ur-encoder.hpp"

#include <sstream>
#include <string>

static ur::ByteVector INKVector(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    return ur::ByteVector(bytes, bytes + data.length);
}

static NSString *INKString(const std::string &string) {
    return [NSString stringWithUTF8String:string.c_str()];
}

@implementation INKURFrames

+ (NSData *)bytes:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = (uint8_t *)data.mutableBytes;
    uint32_t state = 1;
    for (NSUInteger i = 0; i < length; i++) {
        state = state * 1103515245u + 12345u;
        bytes[i] = (uint8_t)(state >> 16);
    }
    return data;
}

+ (NSString *)codeOfType:(NSString *)type contents:(NSData *)contents {
    return INKString(ur::UREncoder::encode(ur::UR(type.UTF8String, INKVector(contents))));
}

+ (NSArray *)framesOfType:(NSString *)type contents:(NSData *)contents
                   length:(NSUInteger)length count:(NSUInteger)count {
    ur::UREncoder encoder(ur::UR(type.UTF8String, INKVector(contents)), length);
    if (count == 0) count = encoder.seq_len();
    NSMutableArray *frames = [NSMutableArray array];
    while (frames.count < count) [frames addObject:INKString(encoder.next_part())];
    return frames;
}

+ (NSArray *)mixturesWithoutTheFirstPartOfType:(NSString *)type contents:(NSData *)contents
                                        length:(NSUInteger)length count:(NSUInteger)count {
    ur::ByteVector message = INKVector(contents);
    uint32_t checksum = ur::crc32_int(message);
    ur::UREncoder encoder(ur::UR(type.UTF8String, message), length);
    NSMutableArray *frames = [NSMutableArray array];
    for (uint32_t number = 1; frames.count < count; number++) {
        std::string frame = encoder.next_part();
        if (number <= encoder.seq_len()) continue;
        if (ur::choose_fragments(number, encoder.seq_len(), checksum).count(0) == 0) [frames addObject:INKString(frame)];
    }
    return frames;
}

+ (NSData *)contentsOf:(NSString *)code {
    ur::URDecoder decoder;
    std::istringstream lines(code.UTF8String ?: "");
    std::string line;
    while (std::getline(lines, line)) decoder.receive_part(line);
    if (!decoder.is_success()) return nil;
    const ur::ByteVector &cbor = decoder.result_ur().cbor();
    return [NSData dataWithBytes:cbor.data() length:cbor.size()];
}

+ (NSArray *)framesOf:(NSString *)code length:(NSUInteger)length {
    NSString *type = [[code substringFromIndex:3] componentsSeparatedByString:@"/"][0];
    return [self framesOfType:type contents:[self contentsOf:code] length:length count:0];
}

+ (NSArray *)framesWithAWrongChecksumOfType:(NSString *)type contents:(NSData *)contents length:(NSUInteger)length {
    ur::ByteVector message = INKVector(contents);
    ur::FountainEncoder encoder(message, length);
    NSMutableArray *frames = [NSMutableArray array];
    for (size_t i = 0; i < encoder.seq_len(); i++) {
        ur::FountainEncoder::Part part = encoder.next_part();
        ur::FountainEncoder::Part other(part.seq_num(), part.seq_len(), part.message_len(),
                                        part.checksum() ^ 1, part.data());
        [frames addObject:[NSString stringWithFormat:@"ur:%@/%u-%zu/%@", type, part.seq_num(), part.seq_len(),
            INKString(ur::Bytewords::encode(ur::Bytewords::style::minimal, other.cbor()))]];
    }
    return frames;
}

@end
