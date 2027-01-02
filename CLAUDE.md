# Inkan Development Guide

## Test-Driven Development

Follow strict TDD: write a failing test BEFORE every code change — features and bug fixes alike. Run the test, see it fail, then write the minimal fix, then run the test again to see it pass. No exceptions, even when the fix seems obvious.

### TDD Rules

1. **Failing test first.** No code changes without a test that fails beforehand.
2. **Test the actual code path.** If a bug is in a delegate callback, the test must go through that delegate callback — not call a helper method directly.
3. **Run tests after every edit.** Never batch multiple edits before running tests. Especially after `replace_all` — read the diff and run the full test suite immediately to catch unintended changes (e.g. replacing inside the method that contains the replacement target).
4. **Never deploy without running the simulator tests and the build-script tests.** The macOS tests only cover storage, crypto, restore heights and the bridge to bc-ur. UI tests catch navigation crashes, layout issues, and delegate wiring. `test_build_scripts.py` covers the build that produces the app. All three suites must pass.

### Running Tests

**macOS (fast, no simulator):** Storage, crypto, restore-height and QR bridge tests only. The bridge needs the sources of bc-ur, which either library build adds to the submodule. Without them the script runs the rest, says so and fails.
```bash
./Inkan/Scripts/run-tests.sh
```

**iOS Simulator (full):** All tests, including UI + monero_c wallet integration.
```bash
cd Inkan && xcodegen generate && xcodebuild test \
    -project Inkan.xcodeproj \
    -scheme InkanTests \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

**Build scripts (needs the armv7 toolchain, the device and the simulator library and their recorded hashes; not the phone or the network):**
```bash
python3 Inkan/Scripts/test_build_scripts.py
```
Run it after any change in `Inkan/Scripts/` or to the libraries, after an Xcode update, and before every deploy.

All test suites must pass before committing. Add tests for any new feature or bug fix, including UI regressions.

The simulator tests must pass in any order. They share one running app, and a test may end before the app has done all it began there. What a test relies on (`INKScreenAwake`, the clock of the lock, background tasks) it sets up itself, and what it replaces it puts back.

### Current Test Coverage (671 tests)
- **INKSecureStorageTests** (38): Encryption round-trip, encryption with the random device key, tamper detection, key derivation, zeroData, key zeroing on HMAC failure; no buffer of a string given back with the secret in it, from its making to `INKZeroString`; strings and bytes made without another copy, the same bytes as before for every passphrase; JSON with the keys filled in afterwards, the same as Foundation writes and reads; the format of the two wallet files (read from files made by another program, each kind with its own keys, every byte authenticated, not opened under the mark of another format)
- **INKFreedMemoryTests** (11): every block of memory looked at as it is given back (`INKFreedMemory.h`) while the app saves and opens wallets in every format, changes the passphrase, unlocks, shows the seed, makes, imports and pairs a wallet: none that the app has made holds a part of the seed, a key or a passphrase; the words given to the labels of the backup screen; nobody blamed for what was in the memory before. The three for the files run on the Mac too
- **INKBruteForceGuardTests** (66): Delay escalation, wipe and the warning before it, a delay that always ends, a Keychain that fails or already has a key (which is never replaced), a counter whose key is gone (an hour's delay and then a count from zero, on the disk at once, with the app stopped at any step, several guards at once, a key or counter that cannot be stored, or a key that is stored although the Keychain reports an error), a counter that is damaged or does not parse (the same hour, no wipe, also when the app is stopped or the file cannot be replaced), one that cannot be read (never taken for none, its count kept if it can be read within the hour, replaced after that, the hour on the disk, a restart, without its key, and when it cannot be replaced), delays that go by the time since the phone was started (the clock set forward or back, or to the limits of its 32 bits in 1970 and 2038, a restart, that time unknown for a moment or always, a counter that holds only the time of the clock), the number of attempts before a correct one, kept until it has been shown, a counter file of the older kind, persistence, Keychain device key and service name, max delay cap
- **INKWalletStoreTests** (36): Save/load, wrong passphrase, overwrite, wipe, guard file wipe, clear cached keys, directory creation, long mnemonic, save return values, restore height inside the encrypted record, records without a height, verdict on an entered passphrase (correct, wrong, not checked, wallet damaged), unreadable key record, a wallet in the older file format, a wallet with its counter and device key as an installed build wrote them (opened, the count kept, nothing wiped or rewritten, also after trouble with the counter), one new salt for both files of each save, files from different saves not used as a pair, damage at any byte of either file, when a wallet needs saving again
- **INKRestoreHeightTests** (21): Block height or date parsing, limits, overflow, 2016 block time change, 30-day margin, today's local date in every time zone, clock behind the build, error messages
- **INKMoneroLockTests** (9): One lock around monero_c for the whole process: every call on any wallet waits for the one under way, backgrounding and releasing a wallet do not wait, the time the app asks iOS for until a backgrounded wallet is closed (none without a wallet, and given back once, also when it runs out), whoever asks for a close told only once the wallet is closed, calls from inside a call, a close requested just before the unlock
- **INKWalletSaveTests** (29): A save replaces wallet.enc and keys.enc together or not at all: no space, a failure and a stop at every step of the save and of its repair, each on-disk state, repair impossible, first save, no plaintext on disk, wipe of leftovers, a wipe stopped at any step finished by the next launch, but only when there is certainly no wallet, leftovers that are links, loading during a save, missing seed, the protection class and the exclusion from backups (set before anything is written and at launch, nothing lost if iOS refuses), a wipe that leaves a file (reported, the count kept, the keys kept if the wallet file is), a new wallet never saved over one that is there and starting without an old count, the seed and the keys erased after use, the conversion of a wallet from the older file format stopped or failing at every step
- **INKPassphraseAttemptTests** (22): An attempt is on disk before anything is decrypted, stays counted if the check never ends, and is taken back unless the passphrase was wrong; an interrupted tenth attempt does not wipe and takes the same number of key derivations right or wrong, for every record format and files of different saves; the number of key derivations for each use of the passphrase, and the zeroing of every derived key; attempts that cannot be recorded, a Keychain that is the reason, no device key, several guards on one file, a guard finding what another one wrote since, a counter file that is missing, unreadable or altered leaving a delay as it is, simultaneous attempts, a wallet wiped during a check or while the counter is read, no passphrase tried or counted in the hour after the device key was lost, how often the counter file is read
- **INKUnsignedTxTests** (19): Each unsigned transaction monero_c loads is disposed of exactly once, with the lock held and before its wallet closes (refused, unreadable, signed, failed, replaced, discarded, closed, released, deferred close), no memory growth, leaving and signing from the review screen; signs real transactions made for the published test seed (`INKUnsignedTxFixtures.h`), reads their payment IDs (none, short, long), refuses a long payment ID made to look short and a short one for a subaddress, signs only the transaction that was shown, refuses one that pays somebody else than it shows, and has no other method that signs
- **INKURBridgeTests** (15): `INKURBridge.mm` with bc-ur itself, on the Mac and in the simulator: codes of one part and of several, in any order, with lost and repeated frames, mixtures of parts, capitals; misread frames, frames of another code, a whole with the wrong checksum, text that is no code; the limit of 5,000 parts and the limits for mixtures from both sides, a code read from its mixtures alone, the strict form of the numbers in a frame, the length of the lines in the result. `INKURFrames` makes the frames with bc-ur's encoder
- **INKScannedCodeTests** (4): from the scanner through the bridge to real monero_c: outputs in both formats, from none to one in each account, refused outputs and their reasons, unsigned transactions shown and signed, the smallest codes of each kind, all in one line and in several; a long code read in a fraction of the time that one long part takes
- **INKReviewTransactionTests** (18): Review screen: whole address and payment ID in groups, wording about integrated addresses, everything visible at 320x480 in the longest case, the wallet's reason for a refusal (several recipients among them) or a failed signing, no signing of a transaction other than the one displayed, advice to scan the outputs when the wallet does not know them, and signing after that, advice to scan again only where it can help, the phone kept on while there is something to compare; the warning about a payment like one already signed since the unlock, and the note about another amount to the same address, which do not get in the way of signing
- **INKSyncScreenTests** (24): Sign, Import Outputs, Export Key Images, Sync and Broadcast screens: the outputs asked for after an unlock, and imported again after Continue, the reason for a refused import or a failed export kept on the screen with the scanner stopped, no advice to scan again where that cannot help, no error drawn as a QR code, the line that a signed transaction can still be sent, layout at 320x480 in every state, screens released when they are left before the work ends; the scanner changing over to another code, ignoring strays and plain QR codes, starting again after a code that cannot be read or too many mixtures of parts, reporting progress only for a frame it took, saying that a code has too many parts until a frame of another one is accepted, and saying when there is no camera
- **INKImportScreenTests** (30): Typing the seed at 320x480: the colour of each word while typing, pasting and editing in the middle, a word with a NUL in it, an unfinished last word when the user goes on, the cursor and what is typed next left alone, red words still importable, nothing left for undo after leaving; no menu but Paste, Select and Select All in the words box, pasted words removed from the pasteboard, also when the user leaves before they arrive; the whole form above a 216-point keyboard with every error, the errors readable, the text not moving inside the words box when the keyboard comes, the words box following the cursor, Return; every title fitting in the centre with iOS 7's fonts, Back buttons with only an arrow, Set Passphrase centred
- **INKOutputsTests** (34): Which outputs the wallet knows as its own: outputs made for the published test seed (`INKOutputFixtures.h`) on subaddresses inside and outside the table of 50 x 200 (also in accounts that have received nothing), in both formats, and transactions that spend them; change accepted on the main address of one of the first 50 accounts and refused elsewhere; the limits on new subaddresses and placeholder outputs, just inside and just outside, in an import and in a transaction; every account and subaddress in use; the memory an import keeps; the table enlarged by an import; an unknown format refused, and an empty list accepted only if the wallet lacks no output; the table completed before the first import, load, signing or key image export, inside the lock and only once, and none of these done when it cannot be, or when the wallet is asked to close meanwhile; the table completed ahead of need once the main screen is shown: the same table whether none, half or all of it was made so, on one thread with a low priority that lets every other call in after each step, operations during it, the wallet closed, released or backgrounded before, during and after it, another wallet opened meanwhile, a step that fails, an error left for whoever asks, and the review screen showing that it works while it waits; a refused import (the bad output first, in the middle, last, or inside a transaction) refused again every time, with the outputs, the balances and the table as they were
- **INKWordListTests** (4): monero_c reading its word lists while the unlock screen waits for the passphrase: once in a process, on a thread with a low priority, with 25 words that are in no list, no attempt counted, nothing shown and no wallet left; the right and a wrong passphrase entered meanwhile
- **INKRandomNumbersTests** (6): the state of Monero's random number generator, found in the simulator library: a wallet that is closed, released or refused leaves no way back to the numbers drawn before; the system's numbers are only added to it, last and inside the lock; the app ends if there are none; new wallets and signatures are sound afterwards
- **INKWalletTests** (53): every wallet offline from the start (all three initialisers), monero_c wallet creation, missing seed or keys, 25-word seed, mnemonic restore, key derivation, wrong-type and garbage UR rejection, unreadable transaction QR contents and unsigned-transaction disposal in monero_c itself (the local patches), a wallet without a file opened without a slow hash and never stored, one with a file as before, a failure to enlarge the table of subaddresses reported, one-transaction one-recipient check (empty, split, no recipient, several recipients, malformed address, short, long, unreadable, unconfirmed and subaddress payment ID, read order), Cupcake UR types for output and key-image export, no file anywhere in the app's container while a wallet is opened, used and closed (all three initialisers, a refused seed; a file that is gone at once is noticed too), every wallet opening when the directory for wallet files cannot be made, a close deferred until the call under way ends, launch sweep of wallet files left in that directory (nothing outside the directory, symbolic links not followed, ownership check, undeletable leftovers, missing directory, an open wallet not disturbed)
- **INKViewControllerTests** (227): Screen structure, navigation, state machine, import flow, wipe flow, QR scanner, layout, animated QR, passphrase change (a failed one leaves the current passphrase in force, the result is shown even when Settings is gone), Settings not counting an unreadable or damaged wallet file as a wrong passphrase, no screen trying a passphrase it does not count, every screen counting an attempt on disk before it decrypts and after the screen is gone, delays enforced and shown on an open screen, a delay shown during a check for an earlier screen ending only if the passphrase was right, an interrupted tenth attempt, an attempt that cannot be recorded (also what helps then), a counter that cannot be read for a while, a check in Settings interrupted while the app is inactive, cached key preservation, the background during an unlock (no wallet left open and no main screen when it ends there or after the return, the time asked of iOS from the tap until the wallet is closed and given back once at every end, also when it runs out, and the same while a wallet is made, imported or paired), the first unlock of a wallet in the older file format (converted once, not while keys.enc is unreadable, failing without harm, not undoing a wipe or a passphrase change, not with the key record of another wallet), no save by an unlock over a wallet file other than the one it opened, thread safety, keyboard handling, nil wallet guard, export view key navigation, mnemonic cleanup, min passphrase length, same passphrase check, screenshot protection and the warning after a screenshot of the words, nothing copied to the pasteboard, wallet lock, the lock after five minutes without a touch (not while the wallet works, a camera scans, or a code or the words are shown; also for the words and the first pairing code of a new wallet, but not before it is saved; what is open then is dropped cleanly, the question about the backup too), sensitive field clearing, no view key kept by the main and settings screens and its erasure after pairing, mnemonic auto-clear timer, 25-word import and invalid-seed rejection, backup wording, C-string zeroing, bundle identifier, an undecryptable guard file that causes an hour's delay and no wipe, the hour without a device key and its reason on the unlock and settings screens, a Keychain that does not work, a wallet made after a wipe not being erased, unlock, import and create working when the directory for wallet files cannot be made, a failed wallet generation said on the create screen, import calling a seed invalid only when monero_c refused it, no advice to wipe and no attempt counted unless the passphrase is wrong or the wallet file fails its integrity check, unlock waiting for another wallet's operation with the spinner showing, restore height entry on import, restore height in the pairing QR for imported, new and older wallets, unlocking with an unreadable key record (which is kept, and the height reported as unknown), pairing repeatedly and after visiting other screens, pairing error without a QR code when there is no view key, saving and passphrase checks off the main thread, a warning before the attempt that wipes, all 25 words visible on the iPhone 4, the screen kept on while scanning, reading and working, a reminder about an unconfirmed backup (stored before the wallet is), the flags of a wallet gone with it, a wipe that fails on every screen, tried again by the next passphrase and reported on the welcome screen and when a new wallet is saved, Wipe and import again for a damaged wallet, also after a restart, an empty passphrase neither tried nor counted, earlier wrong passphrases reported on the main screen, also if the unlock after them showed none, what an unlock, Settings, the import and a new wallet erase from memory, no word of the seed on a screen in the background, the words still to be found after an interrupted backup, an imported seed stored as whole words, connect or sync on the main screen, no swipe back from the edge
- **INKGoldenVectorTests** (5): Inkan protocol golden vectors — key format, Cupcake connect QR, ur:xmr-output, ur:xmr-keyimage, published 25-word seed vector

`INKOldFormat.h/.m` hold wallet files in the older file format and wallet files made by a Python program, and code that writes the older format. The `kINKInstalled...` files come from a build that is in use, so they must always open. Only tests use them.

### Build Script Test Coverage (163 tests)
`Inkan/Scripts/test_build_scripts.py`; one test is skipped unless `INK_DYLD_CACHE` is set, one without `dpkg-deb`, and two if `build-app.sh` has made no app.
- **GateTests** (28): `check_device_binary.py` on small armv7 programs
- **NewCheckoutTests** (4): what a checkout without the libraries says, in these tests, in Xcode and in `run-tests.sh`, and the simulator app compiling before `build-app.sh` has run
- **ImportListTests** (2): the committed iOS 7.1.2 import list
- **WordListTests** (3): the word list the import screen uses, against Monero's `english.h`
- **BuildAppTests** (19): `build-app.sh` in a temporary tree, among others that all of Inkan's own code is compiled with `-fstack-protector-strong`; the same app from the same sources: no times in it or in the archives it links, and a fixed order of the sources
- **LibraryScriptTests** (27): `monero-c-common.sh` on small git repositories (a submodule that was never initialised, another path to the monero_c directory, local patches, source checks, installation, build info, and what makes two builds alike: the version text, the headers of the archives, their order), the build info of the libraries in this checkout, and the committed header
- **ArchiveCheckTests** (8): `check_armv7_archives.py` on small archives and on the ones the app links
- **DeployTests** (9): `deploy.sh`: the SSH options, the copy protocol, the entitlements, the order in which the app is replaced, a failed copy, the tunnel and other programs on its port, nothing named in the wallet's folder, the reminder about both passwords; with stand-ins for every command that could reach a phone
- **PackageTests** (25): `make-deb.py` on a small app: contents, owners, modes, signature, control file and checksum of the package, formats the phone's dpkg can read, the same bytes from the same app, each refusal, the app left as it was (also when the output folder is in it under another name), a warning if a file names the home folder, nothing half written, and the commands in README.md naming this version
- **PackageScriptTests** (9): the scripts that dpkg runs, with every argument it passes and with stand-ins for `dpkg`, `killall`, `su` and `uicache`: no older version over a newer one (also one that `deploy.sh` copied), the app ended first, the home screen refreshed, nothing named in the wallet's folder, and a text saying that the wallet stays
- **ReleaseCheckTests** (14): `release-checks.py`: the tag and the version, two builds that are the same or differ in any part, a build that is not the one its job reported, the hashes in the repository (absent, incomplete, other ones, new ones on request), builds that are not whole, and only the compared app taken for the release
- **WorkflowTests** (15): `.github/workflows/release.yml`, read with the YAML parser of the Ruby that macOS has: its rules, and a list of changes that each break one and must be noticed; its commands with stand-ins for `curl`, `git` and `gh`; that README.md says how to check a download before installing it, with the command from the release's notes

## Quick Build Checks (compile-only, for review/fix workflows)

To check that the app compiles for the simulator, without running the tests:

```bash
cd Inkan && xcodegen generate && xcodebuild build -project Inkan.xcodeproj -scheme Inkan -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

**Common mistake:** Running `xcodebuild` from the repo root. The Xcode project is in `Inkan/`, and `xcodegen generate` makes it.

### Fast Unit Tests (for fix/review workflows)

These run in about three minutes and catch regressions without the overhead of simulator/UI tests:

```bash
# Storage, crypto, restore-height and QR bridge tests (~2 min, 231 macOS tests — no simulator needed)
./Inkan/Scripts/run-tests.sh

# Build scripts (~1 min, 163 tests)
python3 Inkan/Scripts/test_build_scripts.py
```

### Slow Tests (skip during fix workflows, run during full validation only)

```bash
# iOS Simulator tests (~5 min, requires simulator boot)
cd Inkan && xcodegen generate && xcodebuild test -project Inkan.xcodeproj -scheme InkanTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## Build & Deploy Workflow

If `docs/superpowers/local-notes.md` exists, read it before you build a library or deploy.

```bash
# 1. Run tests (all three)
python3 Inkan/Scripts/test_build_scripts.py
./Inkan/Scripts/run-tests.sh
cd Inkan && xcodegen generate && xcodebuild test -project Inkan.xcodeproj -scheme InkanTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# 2. Once in a new checkout, before the tests, and when a library rebuild is needed (see below; hours the first time,
#    minutes once the dependencies are cached):
./Inkan/Scripts/build-monero-c-sim.sh
IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-monero-c.sh
./Inkan/Scripts/archive-manifest.sh write

# 3. Build the app (needs Xcode 13.4.1 at /Applications/Xcode-13.4.1.app for its linker, or INK_LD)
IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-app.sh

# 4. Deploy to connected iPhone 4 (read the warning below first; requires iproxy tunnel on port 2222;
#    deploy.sh does the same and is the way that has been tried; nobody has tried these commands as written)
SSH_OPTIONS=(
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedAlgorithms=+ssh-rsa
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
)
ldid -SInkan/Scripts/Inkan.entitlements Inkan/build/Inkan.app/Inkan
# This must show application-identifier and keychain-access-groups:
ldid -e Inkan/build/Inkan.app/Inkan
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "rm -rf /Applications/.Inkan.new"
scp -O -P 2222 "${SSH_OPTIONS[@]}" -r Inkan/build/Inkan.app root@localhost:/Applications/.Inkan.new
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "chmod -R 755 /Applications/.Inkan.new && chown -R root:wheel /Applications/.Inkan.new && test -s /Applications/.Inkan.new/Inkan && { killall Inkan || true; } && rm -rf /Applications/Inkan.app && mv /Applications/.Inkan.new /Applications/Inkan.app"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "su -c uicache mobile"
```

**Before step 4:**

- If there is a wallet on the phone, ask the user first, and make sure that they have the 25 words on paper. Copying the app leaves `/var/mobile/Documents/` alone, but the app opens those files at its next start.
- **Never install an older version over a wallet that a newer one has saved.** A version that does not know the file format takes the right passphrase for a wrong one and counts it, and the tenth attempt wipes. If one has been installed by mistake, enter nothing and install the newer version again.
- Keep the readers for the older file format (see "Cached keys" under Key Constraints), also in later versions. The first unlock converts such a wallet.

The SSH options are needed because the phone's OpenSSH is old and current macOS does not offer these algorithms by default. `deploy.sh` sets them too.

**Package:** `make-deb.py` makes a Debian package of the built app (README.md, "Make the package yourself"). Its `preinst` stops an older version from replacing a newer one, but can only compare version numbers. Raise `CFBundleShortVersionString` in `Info.plist` for each release, and always when a file format changes.

**Entitlements:** `Inkan/Scripts/Inkan.entitlements` gives the app its Keychain group, `com.phrontizo.inkan`. Never change the group or the application identifier, and never sign without this file. The Keychain keeps the device key under the group. Under another group the app would not find the key. At its first launch it would at once make a new key and replace the counter, and then refuse every passphrase for an hour. From that launch on, signing correctly again does not bring the old state back: the app would find the old key, could not read the new counter with it, and would refuse every passphrase for another hour. An earlier version would wipe the wallet. After any change to the signing, check on the phone that the Keychain works: enter a wrong passphrase, end the app, start it, and enter another. It must say 2/10.

### Rebuilding the libraries

Run `build-monero-c.sh` (step 2) when:

- the checkout is new: the public repository holds no compiled library, no build info and no hashes, and the ten dependency archives that `build-app.sh` links are never committed;
- the `monero_c` pin changes;
- `build-monero-c.sh`, `monero-c-common.sh`, `patch-simplybs-armv7.py` or anything in `Scripts/patches/` changes.

In every one of these cases run `build-monero-c-sim.sh` too. It builds the library the simulator tests use and installs it with monero_c's headers, so that the tests, the header and the device library agree.

Both scripts stop unless monero_c, Monero and SimplyBS are at the commits named in `monero-c-common.sh` and hold only the known local changes. A new pin therefore needs those constants changed as well. `build-monero-c.sh` also stops, without replacing the library, if `check_armv7_archives.py` refuses its output. Each script writes a `.build-info.txt` next to its library with the Xcode, clang and SDK versions, the source commits and the patches.

`Scripts/patches/monero_c/` and `Scripts/patches/monero/` hold the local source patches. The head of each patch says which upstream pull request it follows, if any, and when to delete it. The patches of one tree must not touch the same lines: the scripts find out whether each is applied already by taking it back on its own.

- `monero/0003-open-without-a-file.patch` follows no pull request and stays. It lets a wallet without a file open without a slow hash and with a table of one subaddress. After a change of the pin, check again who uses the values it leaves out; its head names them. Then build and run `Scripts/check-open-without-a-file.cpp`: the genesis block and the ring database key must still be those of a wallet with a file, and no test covers that.
- `monero/0004-refused-outputs-import.patch` follows Monero's pull request 11545 and goes further: a refused import changes nothing. It also limits what one import may ask for, because an import cannot be interrupted: 40,000 new subaddresses and 1,000,000 placeholder outputs. Its head says how these were chosen. Contents in an unknown format are an error. So is an empty list that leaves out outputs the wallet does not have; any other empty list is not.
- `monero/0005-change-address.patch`: change that is not zero goes to the main address of the paying account, which must be one of the first 50, or the transaction is refused. The review screen does not show the change, so nobody would notice otherwise. Keep it. The change is checked on load and again when signing. No test reaches the second check: after a change of the pin or of this patch, build and run `Scripts/check-change-address.cpp`.
- `monero/0006-offline-from-the-start.patch`: every wallet is offline from its construction.
- `monero/0007-version-text.patch`: the build scripts give the version text in the library, `0.18.5.3-22578c3f7-patched` (see "Two builds" below).
- `monero_c/0003-add-system-entropy.patch` adds `MONERO_addSystemEntropy()` (see "Random numbers" under Key Constraints).

`INKWallet.m` knows the errors of 0004 and 0005, and Monero's "Failed to generate key image", by their wording and shows its own text instead (`INKReadableError`). Change both together.

The codes in `InkanTests/INKOutputFixtures.h` and `InkanTests/INKUnsignedTxFixtures.h` come from `Scripts/make-output-fixtures.cpp` and `Scripts/make-unsigned-tx-fixtures.cpp`, which are linked with what `build-monero-c-sim.sh` leaves in the submodule.

The cache of built dependencies is tied to the absolute path of the `monero_c` directory. Under another path the next rebuild makes everything again: it takes hours, and the hashes change. After moving a checkout you can keep the cache: make a symbolic link at the old path, and give both scripts the old path of `monero_c` in `INK_MONERO_C_DIR`. The log must then say "Build cache found" for every package. If it says "No build cache found" or "info mismatch", stop the script. The scripts accept only another path to this same directory, and check it as they do without the setting.

An app-only change does not need a rebuild. After a library build, `build-app.sh` refuses to link until `archive-manifest.sh write` has recorded the new hashes in `Inkan/Libraries/archives.sha256`. First check that `build-monero-c.sh` ended with `=== Build complete ===` and no error.

The combined library, the Boost archives, `libcrypto.a` and `libunbound.a` contain absolute build paths. Their hashes therefore differ in any other folder, and the hashes of one checkout are of no use in another. The paths can also give away the user's name. That is why the public repository holds neither the libraries nor their hashes, and why `.gitignore` lists them. A repository that does hold them needs the library, its build info and the manifest in one commit.

**Two builds** from the same sources, with the same tools and in the same folder, should give the same libraries and the same app byte for byte. Keep these:

- Monero writes the short ID of its last commit into the library. `apply_patches.sh` makes that commit during the build, with the present time and the git name of the builder. `version_tag` in `monero-c-common.sh` therefore gives the text, and both scripts stop if the library has another (`check_version_text`).
- `zero-archive-headers.py` takes the times, users and permissions out of the dependency archives after they are unpacked, and out of the combined library.
- The archives are combined in byte order, whatever the language settings.
- `build-app.sh` sets `ZERO_AR_DATE=1`, or the linker would copy the times of the archive members into the app's debug entries, and sorts the sources, as `find` gives the order of the folder.
- What still makes a difference: the path of the checkout, the path of the SDK, the place of Xcode, and the versions of Xcode, clang and the SDK. The `.build-info.txt` names the versions, not the paths.

A mismatch is suspicious when nobody rebuilt the libraries. Find out why before regenerating anything.

### The release workflow

`.github/workflows/release.yml` runs in the public repository only. A run by hand on 1 January 2027 gave two equal builds and the hashes that are committed. The tag `v1.1` gave the first release on 2 January 2027. A tag `vX.Y` that matches `CFBundleShortVersionString` starts it, or somebody by hand on `main`. Started by hand, it does everything but the release.

1. **check** refuses any other start. It also refuses a tag while there is no `Inkan/Libraries/archives-on-github.sha256`.
2. **build-1** and **build-2**, from nothing, at the same time on separate Macs. They are two jobs with one definition (a YAML anchor and its alias), so they cannot drift apart. Nothing is restored from an earlier run, because SimplyBS does not check what it finds there. The key for Apple's linker and SDK goes to one step, before any code from elsewhere runs in the job. Each also reports one hash of its build as a job output. Never make them copies in a matrix: those share their outputs, and the last one to set an output wins, so code in one could also set the hash of the other.
3. **compare** stops unless each build has the hash that its job reported (code in one job could replace the other job's artifact, but not the output of another job), the two builds have the same app, libraries and build info, and the libraries have the hashes in `archives-on-github.sha256`.
4. **release** waits for the owner's approval, if the environment `release` has a required reviewer (see below). It takes the app by the hash from step 3, signs it with an `ldid` named by its hash, makes the package, attests it and drafts a release. It alone can write, and it compiles nothing.

- **Settings on GitHub:** no file here can make them, and no test sees them. Without them the workflow runs all the same, and nobody is asked before the release job writes.
  - An environment `release` with the owner as required reviewer, for tags `v*` only.
  - An environment `toolchain` for `main` and tags `v*`, which holds the secret `INKAN_TOOLCHAIN_KEY`: a read-only deploy key for the private repository with Apple's files.
  - A ruleset for tags `v*` that forbids changing and deleting them.
  - Actions, General: read-only as the default for the workflow token.
- **`archives-on-github.sha256`** holds the hashes of the libraries for the folder in which GitHub's Macs build. `archives.sha256` is for this checkout, and the two never agree. In the build jobs the committed file takes the place of `archives.sha256`, so that `build-app.sh` checks what it links against the repository.
- **The first file** comes from a run by hand, which proposes it if the two builds are the same. Compare the build info of that run with your own, then commit the file.
- **New hashes:** if the libraries change (see "Rebuilding the libraries"), or the Xcode, the toolchain archive or a folder in the workflow does, start it by hand with `new_hashes`. Then commit what it proposes. If the hashes differ and nobody meant to change anything, find out why first.
- **Rules:** `WorkflowTests` checks them (triggers, permissions, actions named by commit, nothing restored, the key in one step, what the release job may do). It lists every step in order, what each action is given, and every variable, so a harmless change there fails too. Of the commands inside a step it checks only some. Change these tests only if a rule is meant to change. GitHub takes anchors and aliases, but no merge keys (`<<`), which Ruby's parser would accept.
- **`ldid`:** the workflow signs with another one than `brew install ldid` gives. For version 1.1 both (v2.1.5-procursus8 and 2.1.5) gave the same signed program, byte for byte, and the Keychain worked on the phone. After a change of either, see "Entitlements" for what to check.
- **Limit:** the hashes of the libraries are those that the build job reports. Code that took over both build jobs in the same way could report the right ones and still change the app.

### What `build-app.sh` checks

It first deletes any earlier `.app`, so that a build which fails a check leaves nothing to deploy.

- **Linker:** it links with ld64-764 from Xcode 13.4.1. Xcode 27.3's linker leaves the Thumb bit out of code pointers, and the app would crash at launch. `-no_pie` does not fix that, and the gate refuses it: the gate finds the pointers through the rebase table, which only a position-independent binary has.
- **Post-link gate:** `check_device_binary.py` refuses a binary the phone could not run, and then no `.app` is made. If it reports an import that is not in `ios-7.1.2-imports.tsv`, run `list_ios7_imports.py` (usage at the top of the file; it needs a copy of the phone's shared cache). It adds the import if iOS 7.1.2 has it and says so if not.
- **Stack protection:** Inkan's own code is compiled with `-fstack-protector-strong`. Monero's build sets the same option itself, for Monero, monero_c and bc-ur. The build scripts set nothing for the other libraries (Boost, OpenSSL, libsodium, unbound, ZeroMQ). Some object files in each of their archives call `___stack_chk_fail`, so they are protected at least in part: clang turns the weaker `-fstack-protector` on by itself for this target. There is no `-O` setting for Inkan's own code; leave it so.
- **Restore height:** the constant `RESTORE_HEIGHT` in `build-app.sh`, never fetched. Raise it, with its date, for each release. `INK_RESTORE_HEIGHT` overrides it for one build (7 or 8 digits, not below the constant).

## Key Constraints

- **Target:** iPhone 4, iOS 7.1.2, armv7
- **Language:** Objective-C (no Swift, no blocks-based NSThread API)
- **Crypto calls:** Must run on NSThread with 4MB stack (default 512KB overflows). Uses monero_c, called only from `INKWallet.m`.
- **One thread in monero_c:** `INKWallet` has one lock for the whole process, and its calls wait for it. On the main thread only call `requestClose`, `requestCloseThen:`, `discardUnsignedTransaction:`, `completeSubaddressTableInBackground`, `loadWordListsInBackground` or `isWorking`, or release a wallet; all of these return at once. While the unlock screen first waits for the passphrase, and for about ten seconds after an unlock, the lock is taken most of the time, so any other call there would be felt.
- **Table of subaddresses:** monero_c recognises outputs and change by a table of the wallet's subaddresses. It must cover 50 accounts with 200 subaddresses each before anything is looked up in it; with a smaller one monero_c refuses outputs that belong to the wallet. A wallet opens with a table of one, because the rest takes the phone about ten seconds. `-[INKMoneroHandle completeSubaddressTable]` adds it. Every `INKWallet` method that imports outputs, loads or signs a transaction or exports key images calls it first, inside the lock, and does nothing else if it returns NO: a step failed, or the wallet is to be closed. A new method that uses outputs or subaddresses must do the same. The main screen has the table completed in the background once it is shown, one account at a time. That only saves waiting: nothing may rely on it.
- **No wallet files:** `INKWallet` gives monero_c an empty path, so that a wallet exists in memory only and nothing of it reaches the flash. Never give it a path, and never store a wallet: one opened without a path has no key to encrypt a file with, and monero_c refuses. At launch the app removes whatever is in `com.phrontizo.inkan.wallets` inside the temporary directory, the place for such files if a version ever writes them. Keep that sweep.
- **QR codes:** `INKURBridge` is the only way from a scanned frame to bc-ur, on the phone, in the simulator and in the tests on the Mac; there is no stand-in for it. It checks the form of every frame itself before bc-ur sees it, because bc-ur reads numbers loosely and makes an entry for every part a frame announces. A code may have 5,000 parts (`INKURMaximumParts`; `INKURBridge.h` says why). The scanner reports longer ones to the screen, which says so.
  - Frames numbered above the number of parts are mixtures of several parts. bc-ur keeps them and goes through all of them for each frame, on the main thread. The bridge takes them only of codes of up to 50 parts, and 150 at most. Cake Wallet shows none: monero_c gives it each part once, and it shows these over and over (checked in its public source on 31 December 2026). Another wallet that goes on with mixtures instead could not be read if a part was missed in a code of more than 50.
  - The result is several lines of up to 1,000 bytes of contents each, not one part: monero_c's time for a part grows with the square of its length. Look for the type of a code at the start of its first line.
- **Random numbers:** Monero draws every random number from one state, which leads back to the earlier ones: seeds, and the secrets of signatures, from which the spend key follows. `-[INKMoneroHandle close]` therefore mixes 32 bytes from the system into it, inside the lock and after the wallet is closed. If the system gives none, the app ends. `check_device_binary.py` refuses a binary in which `_init_random`, which seeds the state at launch, is not among the initialisers: the numbers would then be the same at every start.
- **No TLS:** `thread_local` and `__thread` are remapped to `static` at compile time, so on the armv7 build every thread shares these variables. Do not add a refresh, a daemon connection, transaction creation, submission or a log configuration call without first reviewing what it does with thread-local variables in monero_c, Monero and the libraries they use.
- **monero_c pin:** Must stay at or above Monero 0.18.5.3. Older versions do not check at signing time that the destinations shown match the ones signed, so a prepared QR code could show one recipient and pay another.
- **Screen:** 480pt height — account for nav bar (64pt) + keyboard (216pt) in all layouts
- **Navigation:** push screens on `INKNavigationController`. It gives every Back button only an arrow; iOS 7 would put the previous title beside it and push the new title off centre
- **Seed word list:** `INKEnglishWords.h` is made from Monero's `english.h` by `Scripts/make-english-words.py`. Run it when the monero_c pin changes
- **NSThread:** Use `initWithTarget:selector:object:` not `initWithBlock:` (iOS 10+)
- **NSString:** Use `rangeOfString:` with `.length > 0`, NOT `containsString:` (iOS 8+). `.location != NSNotFound` is YES for a string that is nil, so a test written with it passes when there is no string
- **Background:** No wallet should be open while iOS has the app suspended, because its secret keys would stay in memory. Keep that although a wallet has no file.
  - `applicationDidEnterBackground:` closes the wallet of the main screen. An unlock that ends in the background, or after the return to the app has replaced its screen, closes the wallet it has opened and shows no main screen. The screens that make, import or first pair a wallet close theirs as soon as they have read its keys.
  - The main thread must not wait for the close, because iOS ends an app that takes too long to go to the background. `INKBackgroundTime` asks iOS not to suspend the app until the wallet is closed. Begin it before a wallet is opened, and end it once, whatever happens. If iOS allows less time than that, the wallet stays open until the app comes back.
  - `INKBackgroundTime` is also around each check and save in Settings and the save in Set Passphrase.
  - No word of a stored seed stays on a screen, in its layers or in a property when the app goes to the background, and a seed decrypted meanwhile is not shown. After a backup that was interrupted, the user finds the words under Settings, and the reminder after each unlock says so.
  - Exception: between making or importing a wallet and saving it, the seed stays in memory, also in the background. It is stored nowhere yet. Without the exception every lock of the phone while the user chooses a passphrase would throw away the 25 typed words or the new wallet. The passphrase screen shows none of the words.
- **Lock without a touch:** `INKAppDelegate` locks the app after five minutes without a touch, by the same path as the background: when it is unlocked, and when it shows the 25 words or the first pairing code of a new wallet, which is stored by then. Not before that: a lock would lose the wallet or the typed words. `INKApplication` reports the touches, also those on the keyboard and on questions. The time does not run while `INKScreenAwake` has an owner (camera, codes, the 25 words, unlocking, signing: 10 minutes at most), a call into monero_c is under way or `-[INKSettingsViewController isWorking]`. New work that a lock must not interrupt has to be covered by one of these. `startReadingFor:` only holds off the phone's own Auto-Lock, for somebody who compares a transaction: the five minutes count all the same. A screen that holds secrets or a question listens to `INKAppWillLockNotification`. No question may stay above the unlock screen, where anybody could answer it.
- **Secrets on the way between screens:** seed, keys and passphrases are `NSMutableString`, handed on without a copy, and erased once with `INKZeroString` by whoever has them last. It writes zeros of 8 bits over the characters. Wider ones would move the string to a new buffer and give the old one back with the secret in it, and the string would look just as empty: only a test that looks at the buffers shows the difference. A property for one is `strong`, never `copy`.
  - Make them with `INKSecretString`, `INKSecretBytes` or `mutableCopy`, and JSON with `INKJSONWithSecrets`. `dataUsingEncoding:`, `UTF8String`, `stringWithUTF8String:`, `initWithData:encoding:`, `componentsJoinedByString:` and `NSJSONSerialization` each leave a copy that nobody can overwrite. `INKFreedMemoryTests` fails if one is used on a secret in a path it goes through.
  - Out of reach, and not to be claimed otherwise in a comment: UIKit's copies of what is typed, pasted or shown, and the pictures of it; the pairing code, a picture with the view key in it, and what Core Image keeps of it; monero_c's own copies of the seed and the keys; `NSJSONSerialization`, only for a key that is not 64 hexadecimal digits, which monero_c never makes.
- **Pasteboard:** Inkan copies nothing to it, and empties it after a paste into the seed box.
- **Imported seed:** what is stored is the seed that monero_c gives for the key, with whole words, not what was typed. No answer is an error.
- **Cached keys:** `keys.enc` holds the restore height, the address and the keys. Unlock always derives the wallet from the seed and uses only the restore height. A key record that opens although `wallet.enc` does not shows that the passphrase was right.
  - Both files of a save have the same random salt, new for each save, so that one PBKDF2 run opens both. Each file has its own encryption and authentication keys (`INKRecordKind` in `INKSecureStorage.h`).
  - Files with different salts, or only one of them in this format, are not from one save. They are not used as a pair: the keys and the height are ignored.
  - Files in the older format each have a salt of their own. The first unlock saves them again (`needsSavingAgain`), once monero_c has opened the seed and its address matches the one in `keys.enc`. If the address differs, the height becomes 0. If `keys.enc` cannot be read, nothing is saved.
  - The unlock screen saves a wallet again only while `wallet.enc` is still the file it opened (`walletFileIsStill:`). Opening takes seconds, and another screen may have changed the passphrase or wiped the wallet meanwhile.
- **Passphrase change:** `INKWalletStore` replaces both wallet files in one step. Accepted gap: if iOS ends the app just after that step but before the "Passphrase Changed" message, the new passphrase applies and the user has not been told. Closing it would mean accepting both passphrases for a time. The README tells users to try the new one.
- **Wrong passphrases:** The counter `.ink_s0` is encrypted with the device key from the Keychain. What `INKBruteForceGuard` does when it reads it:
  - The file is there but cannot be read, for a moment or for good (a bad block, or it belongs to root): no wipe, and no passphrase is tried for an hour. The old file stays where it is meanwhile and counts again as soon as it can be read. The hour is in `.ink_s0.new`, which then replaces it, and the count starts from zero. Never take such a file for a missing one: the count would start from zero at once. `.ink_s0.new` goes whenever `.ink_s0` has been read, or an old one would end the hour of the next time.
  - The file does not decrypt or parse although the key is there: no wipe. No passphrase is tried for an hour, and the count then starts from zero, with the same key. Whoever can damage the file can also delete it, which resets the count at once, so a wipe would only punish an owner whose phone wrote it badly.
  - The key is gone (exactly `errSecItemNotFound`, and no `.ink_dk`, a key file that the app moves into the Keychain): no wipe. No passphrase is tried for an hour, and the count then starts from zero with a new key. The new counter is written to `.ink_s0.new` before its key is stored, and then replaces `.ink_s0`. Keep that order: earlier versions take a new key next to the old counter for tampering and wipe. Keep `.ink_s0.new` if storing the key fails, as the key may have been stored all the same.
  - Any other Keychain error, or a new key or counter that cannot be stored: nothing is replaced or wiped, and no passphrase is tried until it works. The screens point to the 25 words, in case it never does. If the Keychain is the reason, the screens say so (`INKPassphraseKeychainFails`).
  - No counter file and no way to store a key: wrong passphrases are counted in memory only, and the unlock screen says that there is no delay and no wipe (`cannotKeepCount`).
- **Delays:** They go by `+[INKBruteForceGuard uptime]`, the present time minus `kern.boottime`, stored as `lastUptime` beside `lastAttempt`. Setting the clock moves both, so the difference stays the same. Every value in the counter must be a number or null, or earlier versions refuse the file.
  - Do not refuse a start at or before 1970, or a negative time: anybody can set the clock so that they come about. The difference is taken in 32 bits, as wide as the phone's seconds.
  - If the present uptime is smaller than the stored one, the phone has been restarted, and the last delay starts again, once, even if it was over before.
  - Never let the clock decide because the uptime is unknown. The delay then goes by the time that the guard has seen pass, and the stored `lastUptime` stays as it is. If `lastUptime` is null, it was unknown at the attempt, and the delay starts again, once.
  - Only a counter without the key `lastUptime` comes from an earlier version. It goes by the clock once more.
- **Attempts before an unlock:** A correct passphrase clears the count and adds it to `attemptsNotShown` in the counter. The main screen shows that number and then has it cleared (`attemptsWereShown`), because an unlock can end without a main screen.
- **Wiping:** `wallet.enc` goes first, so that a wipe that was stopped can be finished at the next launch. Keep that order. `-wipe` returns NO if a file with the seed or the keys is still there. The counter and its key then stay: do not call `reset`, and tell the user (`INKWipeFailedMessage`). If `wallet.enc` itself cannot be removed, `keys.enc` stays too: only it shows that the passphrase of a damaged wallet is right, and without that nobody is offered the wipe again. If `wallet.enc` is gone and another file is not (`wipeIsUnfinished`), the welcome screen says so, and the unlock screen tries again with each passphrase.
- **New wallets:** Save one that was just made or imported with `saveNewMnemonic:...`, which refuses if there is a wallet or if that cannot be told. It also clears what an unfinished wipe left, and stores the backup reminder before the wallet.
- **Protection class:** The wallet files get `NSFileProtectionCompleteUntilFirstUserAuthentication` and are left out of backups (`INKProtectFile`). Nothing may depend on it. Not `NSFileProtectionComplete`: the phone can lock during a save or an unlock. `.ink_s0` gets neither, for the reasons at `protectWalletFiles`.
- **Secrets from the store:** `checkPassphrase:...` hands out mutable strings. Erase them with `INKZeroString` and `eraseKeys:`.
- **NEVER wipe wallet data** during deploy. Only replace app files. Wallet data lives in /var/mobile/Documents/ and must only be wiped by explicit user request. See the warnings under "Build & Deploy Workflow".

## Post-Fix Checks (for automated review/fix pipelines)

After fixing code issues, run these project-specific checks to prevent regressions:

1. **Test counts in CLAUDE.md:** If you added or removed tests, update "Current Test Coverage" and "Build Script Test Coverage" above, and the counts under "Fast Unit Tests". Grep for the old count and update it.

2. **xcodegen:** If you added, removed or renamed Objective-C source files, run `cd Inkan && xcodegen generate` before building.

3. **Release workflow:** If you changed a script that `.github/workflows/release.yml` runs, or the workflow, run `test_build_scripts.py WorkflowTests ReleaseCheckTests`.

4. **Licences:** If you changed the monero_c pin, or what `build-app.sh` links, update `THIRD-PARTY-NOTICES`. It says how its list was made.
