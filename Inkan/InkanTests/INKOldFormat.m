#import "INKOldFormat.h"

@interface INKSecureStorage (Private)
+ (NSData *)encryptData:(NSData *)plaintext
              masterKey:(NSMutableData *)masterKey
                   salt:(NSMutableData *)salt
                   mark:(const uint8_t *)mark
                keysFor:(NSString *)name;
@end

@implementation INKSecureStorage (OldFormat)

+ (NSData *)encryptData:(NSData *)plaintext withPassphrase:(NSString *)passphrase {
    static const uint8_t mark[4] = { 'I', 'N', 'K', 0x01 };
    NSMutableData *salt = [self randomSalt];
    return [self encryptData:plaintext masterKey:[self deriveKeyFromPassphrase:passphrase salt:salt]
                        salt:salt mark:mark keysFor:nil];
}

@end

NSData *INKDataFromHex(NSString *hex) {
    NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
    for (NSUInteger i = 0; i < data.length; i++) {
        unsigned int byte = 0;
        sscanf([hex substringWithRange:NSMakeRange(i * 2, 2)].UTF8String, "%2x", &byte);
        ((uint8_t *)data.mutableBytes)[i] = (uint8_t)byte;
    }
    return data;
}
