// INKOldFormat.h — wallet files as other programs wrote them, and the older
// file format of Inkan, which the app only reads.
#import <Foundation/Foundation.h>
#import "INKSecureStorage.h"

@interface INKSecureStorage (OldFormat)
/// A record of the older file format: "INK\x01", with a salt of
/// its own. For combinations only. That real wallets still open is shown by the
/// files below, which this code has not written.
+ (NSData *)encryptData:(NSData *)plaintext withPassphrase:(NSString *)passphrase;
@end

/// The bytes that `hex` stands for.
NSData *INKDataFromHex(NSString *hex);

// The wallet in all the files below: the published test seed. Passphrase
// "testpass123", 600,000 rounds of PBKDF2, restore height 3123456.
static NSString *const kINKFilePassphrase __unused = @"testpass123";
static NSString *const kINKFileSeed __unused =
    @"washing thirsty occur lectures tuesday fainted toxic adapt "
    @"abnormal memoir nylon mostly building shrugged online ember northern "
    @"ruby woes dauntless boil family illness inroads northern";
static NSString *const kINKFileAddress __unused =
    @"42zWsfoYWfh2Fsd5td3WM6g7xJL8xrdiAhhHK6YMxv373gh4z3w936r3cABACqN5ctVyMHWGwv6sagoBjqie3KB386epyCY";
static NSString *const kINKFileViewKey __unused = @"513ba91c538a5a9069e0094de90e927c0cd147fa10428ce3ac1afd49f63e3b01";
static NSString *const kINKFileSpendKey __unused = @"c0af65c0dd837e666b9d0dfed62745f4df35aed7ea619b2798a709f0fe545403";

// wallet.enc and keys.enc, in the older file format, written by the storage code of that time.
static NSString *const kINKOldWalletFile __unused =
    @"494e4b01ead655e5130738225fd083964a1c66815c1764a4f82dd62f309f76cb7b0f0aa460ce3f1fc99755dd"
    @"cd13004918f28231bc74cee296a2fb251b42d999bc9a070ce3d698421e8665f1f4c6acc8634271a5791ece28"
    @"bc033871b95f8957ea0e4726d43c2e5be7d9d0df67ffa834e3ee6f91b5a13db4384ce4178eb73dc448e8e77f"
    @"b571cda46010512dce271377bfc6afd8f84199777ed232c7e41bf93dfbad14e93df1017169dd8782dc1acced"
    @"f7d51c97c015eabded6b3efbe0c604e355797f869f3ae6239a02183a5dee8af04caa7d51e9cc780e5005841c"
    @"669888e31ad49113727bdc7d65b2af5e711143d5394074624f4ccf7896f254e0ab11d3467d39a432";
static NSString *const kINKOldKeysFile __unused =
    @"494e4b01787bb57aadcc63e3f9a711f1a291812f4b5c22eaeb5b21ef25391b5509bbd8a39d51427b5697abf0"
    @"ad3193e5457075cba32355522c59533d83338195c9159ad6f00cc8abb7c631f6cb82344b66f4792d1ed7f8ab"
    @"685c0d99770523f57efde9949ccd0c77e88334eff7cdaec81de1817df5a74cf75a5d614e886651ad33b4da02"
    @"cfc496466f1aceed7aada43ddae5ffbdf0dc42e1e26af55aa2b46df306925b5190f7b4a05f1c1ad7e4b8cddf"
    @"e9627ad180143b6dfd86119d44ad3fbaecef4495429e0d08183ce3283aa0c27df33af6a994d07b6ee682b45a"
    @"af74b1422be7b61a32b0ee0bb2722fff69c60543b27e29b39e04fbbcfd9b36f8266929c56e56a778962e1422"
    @"2c1a897bbe2c9bc3d19f8242ca0e805bb1cf79f3b765bb8fda4fa48acfa940959ebf1881db425f6ebc488385"
    @"f27748d52e137a2d42ab4dc6bc4277544307a97f7f31b3522dfe165504baa1e1f2d5b2646e3b52b6ae1f263d"
    @"02ffde00a4f05c7907143426c0f4ecdb7515fa87";

// The same in the present format, written by a Python program with openssl from
// the description of the format. The salt is 10 11 ... 1f.
static NSString *const kINKV3WalletFile __unused =
    @"494e4b03101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f4731df76f7f4ad65"
    @"1ec830164eb9d8423478d4fc83c47890fc76293dd8bae47fb8e68b23e3c1872877346092e25ffcf9be96dbb0"
    @"2892c15ddff09aa9f102e699850fb5e670665eedf3fc77454b0f640222cf069934a3d9dfe4ad20beafe5275f"
    @"3aec9cdbdcb79e82a32cf8f8fe8979f62c0c27516e98c3653cfff36e854db6b3172cae01cdad86d35fee4ab1"
    @"5e08fe1347d683d2e6231746a14b5b39559629627a0d20a9bae31b144f0b7006b386156293800f1c47d3d8c9"
    @"8da4ac34fbad031d7e5224f8cd3d2c6d7ed957598dcb8b69bb00e5a939b4ef9b6e65c9a13eebdc1b";
static NSString *const kINKV3KeysFile __unused =
    @"494e4b03101112131415161718191a1b1c1d1e1f303132333435363738393a3b3c3d3e3f2c7a4954157a550f"
    @"ddc786d9c04fad604695928124cf0f92b954de542070ea55397c5fa2f99d52d0db7bbd26945d3d2c26e814fc"
    @"cf58a214ec3e7e53c99671bf48070761086b24d220d4bcea8c7f6eaeb72a0e1ee073524e753436baaf33427a"
    @"4aa7ec38b2b245addcd16f12af64ac68734bf6a34e52472915efed40f2a98a64aab7055e59e722ea3e05b7ae"
    @"d857d151ad2e51f06e97b434dd5ae3c92dd29e122f84c6bd004638f2614dad429c0375c7ff0d03979f2282c3"
    @"492114c3334310afa5570c8531363f8074b33bc34f25745c2a3fcff3cc2af94d2d1c6b5b77b5fd39a61c5381"
    @"1a1de4a91cd7e9d6899091334576844cbb05d017ebfa36f13aff8cf1d5e90da4e4af2260553881d91c2bd7a4"
    @"7eeca2db6374a40533f213964a47532df2a9f226cea080edf7aee5515f93c47664f420c857348c0ac9f8e411"
    @"43d43d7aaa64160256a9ced451701069225ea19d";
