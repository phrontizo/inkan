// INKRestoreHeight.h — turns what the user types on the import screen into the
// block height Cake Wallet starts scanning from.
//
// Pure functions: no network, no storage, and no reading of the device clock.
// The caller passes in the current date.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, INKRestoreHeightError) {
    INKRestoreHeightErrorNone = 0,
    INKRestoreHeightErrorBlank,         ///< Nothing entered.
    INKRestoreHeightErrorUnrecognised,  ///< Neither digits nor YYYY-MM-DD.
    INKRestoreHeightErrorNoSuchDate,    ///< Right form, but not a calendar date.
    INKRestoreHeightErrorFutureDate,    ///< A date not yet reached in any time zone.
    INKRestoreHeightErrorTooHigh        ///< A height the chain cannot have reached.
};

/// Estimated height of the Monero main chain at a Unix time, 0 before the
/// chain began. This is the plain estimate, without a safety margin.
uint64_t INKEstimatedBlockHeight(int64_t unixTime);

/// Reads a block height (digits only) or a date (YYYY-MM-DD, taken as midnight
/// UTC). White space around the value is ignored. A date becomes its estimated
/// height less 30 days of blocks, never below 0. A date may be up to 14 hours
/// ahead of now, so that today's local date is accepted in every time zone.
/// A height is returned as typed.
///
/// @param text        What the user entered; may be nil.
/// @param buildHeight The chain height when the app was built.
/// @param now         The current date.
/// @param height      Set only when the result is INKRestoreHeightErrorNone.
INKRestoreHeightError INKParseRestoreHeight(NSString *text,
                                            uint64_t buildHeight,
                                            NSDate *now,
                                            uint64_t *height);

/// The message to show for an error; nil for INKRestoreHeightErrorNone.
NSString *INKRestoreHeightErrorMessage(INKRestoreHeightError error);
