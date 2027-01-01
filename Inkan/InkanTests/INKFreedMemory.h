// INKFreedMemory.h — what is still in a block of memory when it is given back.
#import <Foundation/Foundation.h>

/// Runs `work` and looks at every block of memory that any thread gives back
/// meanwhile, before the system can clear it: iOS 7 does not. Returns a line for each
/// one with a part of a secret in it, 8 characters or more: the library that made it, the
/// functions that gave it back, and those that made it, the innermost first. A block that
/// realloc has moved counts too, as the old place keeps its contents.
///
/// Leaves out the blocks that UIKit or monero_c made for themselves, which the app cannot
/// reach. A copy that Foundation made because the app asked for it is the app's.
///
/// A secret is a string, looked for with 8 and with 16 bits to a character, or data.
/// Parts of the word "passphrase" do not count, as they are in names of classes too.
/// `work` has an autorelease pool of its own. What lives on after it is not seen.
NSArray *INKFreedWith(NSArray *secrets, void (^work)(void));
