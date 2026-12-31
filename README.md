# Inkan 印鑑

Inkan is an air-gapped Monero signer for a jailbroken iPhone 4. It keeps the private spend key on the phone and exchanges data with [Cake Wallet](https://cakewallet.com) through animated QR codes. Cake Wallet holds a view-only copy of the wallet: it shows the balance, prepares transactions and broadcasts them. Inkan signs them.

## Status

- **Inkan works on a real phone.** On 31 December 2026 a wallet created in Inkan on an iPhone 4 (iOS 7.1.2) signed a real payment. Cake Wallet sent it, and the Monero network confirmed it. Importing a wallet from its 25 words has been tried on the phone as well.
- It has been tried on one phone, with few payments. Start with a small amount, and keep your 25 words on paper.
- Nobody has audited the code.
- The [roadmap](todo.md) lists ideas for later versions.

## What it does

- Creates a Monero wallet, or imports one from its 25-word seed and a restore height or creation date.
- Pairs with Cake Wallet, which treats Inkan as a Cupcake device.
- Imports outputs from Cake Wallet and exports key images to it, so that Cake Wallet can show the right balance.
- Shows a transaction's whole recipient address, its payment ID if it has one, the amount and the fee, and signs it if you agree. A transaction must pay exactly one recipient; Inkan refuses anything else.
- Encrypts the seed and the keys with your passphrase, and wipes them after 10 wrong passphrases.
- Locks when it goes to the background.

## Requirements

### Phone

- iPhone 4 (armv7) with iOS 7.1.2
- Jailbroken with [Lyncis](https://lyncisjb.com) or Pangu
- OpenSSH from Cydia, to copy the app to the phone

### Mac

- A current Xcode. Its compiler builds everything. Last used: Xcode 27.3.
- Xcode 13.4.1, for its linker and its iOS 15.5 SDK (see step 1 below)
- Python 3
- Go, to build the libraries: `brew install go`
- XcodeGen, for the simulator tests: `brew install xcodegen`
- `ldid` and `libimobiledevice`, to sign the app and copy it to the phone: `brew install ldid libimobiledevice`

## Building

Nobody has followed steps 1 to 3 as written from a new checkout yet.

### 1. Install Xcode 13.4.1 and copy its SDK

Download the [Xcode 13.4.1](https://developer.apple.com/download/all/?q=xcode%2013.4) `.xip` file, then:

```bash
xip -x Xcode_13.4.1.xip
mkdir -p ~/Dev/armv7-toolchain
cp -RL Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk
mv Xcode.app /Applications/Xcode-13.4.1.app
```

Keep this Xcode. The linker in Xcode 27.3 makes an app that would crash when it starts on the phone, so `build-app.sh` uses the older one.

### 2. Get the sources

```bash
git clone https://github.com/phrontizo/inkan.git
cd inkan
git submodule update --init --recursive
```

The submodule is monero_c, with Monero inside it. The download is large.

### 3. Build the libraries

The public repository holds no compiled libraries, because they contain folder names of the Mac that built them. Build them once in a new checkout:

```bash
IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-monero-c.sh
./Inkan/Scripts/archive-manifest.sh write
./Inkan/Scripts/build-monero-c-sim.sh
```

- `build-monero-c.sh` downloads the sources of Boost, OpenSSL, libsodium, Unbound and ZeroMQ, and builds them and monero_c for the phone. It takes hours the first time. If it worked, it ends with `=== Build complete ===`. If it did not, stop here.
- `archive-manifest.sh write` records the hashes of these libraries in `Inkan/Libraries/archives.sha256`. `build-app.sh` checks every library it links against that file, so that none changes unnoticed. The public repository has no such file: the hashes depend on the folder the libraries were built in, so yours are of use only in your checkout.
- `build-monero-c-sim.sh` builds the same library for the simulator. That takes hours the first time too. Only the tests need it, not the app on the phone.

| To | you need |
| --- | --- |
| build the app | `build-monero-c.sh`, then `archive-manifest.sh write` |
| run the tests in the simulator | `build-monero-c-sim.sh` |
| run the tests of the build scripts | all three |
| run the tests on the Mac | none of them |

Both builds stop if the sources are not the expected commits with the patches in `Inkan/Scripts/patches/`. Next to its library each writes a `.build-info.txt` file, which names the compiler, the SDK, the sources and the patches. Git ignores the libraries, these files and the hashes. Do not publish the libraries, or the app that is linked from them: the folder names in them can contain your user name.

If `build-app.sh` later reports that a hash does not match and you did not rebuild the libraries, do not run `archive-manifest.sh write`. Find out what changed the files. [CLAUDE.md](CLAUDE.md#rebuilding-the-libraries) says when to rebuild after a change.

### 4. Build the app

```bash
IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-app.sh
```

The result is `Inkan/build/Inkan.app`, about 22 MB. The build makes no network request. It checks the binary, and makes no app if the phone could not run it.

### Tests

```bash
./Inkan/Scripts/run-tests.sh
python3 Inkan/Scripts/test_build_scripts.py
(cd Inkan && xcodegen generate && xcodebuild test \
    -project Inkan.xcodeproj -scheme InkanTests \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro')
```

The first command tests storage, encryption and restore heights on the Mac. The second tests the build scripts. The third runs all the app's tests in the simulator; name a simulator that your Xcode has. Step 3 says which libraries each one needs.

## Preparing the phone

Steps 1 and 2 depend on other people's websites, and we have not checked lately that they still work as described.

1. **Install certificates.** In Safari on the iPhone, open `http://tlsroot.litten.ca`. Tap **Signed iOS Bundle (iOS 5+)**, then **Install** three times, then **Done**.
2. **Jailbreak.** In Safari, open `https://lyncisjb.com` and tap **Jailbreak**. If Safari crashes, try again; it can take a few attempts. When it works, Cydia appears on the home screen.
3. **Install OpenSSH.** Open **Cydia**, search for **OpenSSH** and install it.
4. **Change the SSH password.** The default for `root` is `alpine`, and everybody knows it.

## Installing the app

**Do not install an older version of Inkan over a wallet that a newer one has saved.** The older version may not know the format of the files. It then counts even the right passphrase as wrong, and the tenth attempt erases the wallet. If it has happened, enter nothing, and install the newer version again.

Before you install a new version, make sure that you have the 25 words of your wallet on paper.

Connect the iPhone by USB. `deploy.sh` has installed the app on an iPhone 4 with iOS 7.1.2. The commands under it do the same, but nobody has tried them as written.

```bash
./Inkan/Scripts/deploy.sh
```

The script signs the binary with `ldid`, opens an SSH tunnel over USB with `iproxy`, copies the app to `/Applications/`, sets its permissions and refreshes the home screen. The old app stays until the copy is complete. If an earlier `iproxy` still uses port 2222 on the Mac, the script stops it. If another program uses the port, the script says so and ends. The script does not touch wallet data.

By hand, in one terminal window. The phone's SSH server is old, and connecting to it needs algorithms that a current macOS does not offer by default. `SSH_OPTIONS` turns them on. `deploy.sh` does the same.

```bash
SSH_OPTIONS=(
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedAlgorithms=+ssh-rsa
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
)
ldid -SInkan/Scripts/Inkan.entitlements Inkan/build/Inkan.app/Inkan
ldid -e Inkan/build/Inkan.app/Inkan   # must show application-identifier and keychain-access-groups
iproxy 2222 22 &
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "rm -rf /Applications/.Inkan.new"
scp -O -P 2222 "${SSH_OPTIONS[@]}" -r Inkan/build/Inkan.app root@localhost:/Applications/.Inkan.new
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "chmod -R 755 /Applications/.Inkan.new && chown -R root:wheel /Applications/.Inkan.new && test -s /Applications/.Inkan.new/Inkan && { killall Inkan || true; } && rm -rf /Applications/Inkan.app && mv /Applications/.Inkan.new /Applications/Inkan.app"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "su -c uicache mobile"
```

## Using it

### Before you make a wallet: turn on Airplane Mode

An air gap only works if the phone stays offline. Do this once the app is installed, and before you create or import a wallet:

1. On the iPhone, open **Settings** and turn on **Airplane Mode**.
2. Check that **Wi-Fi** and **Bluetooth** are off as well. Both can be turned on again while Airplane Mode is on.
3. Take out the SIM card, if there is one.

Leave it like this for as long as there is a wallet on the phone. Inkan needs no connection: everything goes through the camera and the screen. It neither turns Airplane Mode on for you nor warns you when it is off, so look for the aeroplane symbol at the top of the screen before you unlock.

You can still install a new version, because `deploy.sh` uses the USB cable.

### First start

1. Tap **Create New Wallet** or **Import from Mnemonic**. An import needs the 25 words and a [restore height](#restore-height) or the date the wallet was created. As you type, a word of Monero's English list turns green. A word that is not in the list turns red and is underlined: check it against your paper. Green words can still be the wrong words or in the wrong order. Inkan checks the seed when you tap **Import**.
2. Choose a passphrase of at least 8 characters. A longer one is better: see [Security](#security).
3. For a new wallet, write the 25 words on paper. Whoever has them has the money. Without them, a lost or broken phone means the money is gone. Until you tap **I've Written It Down**, Inkan reminds you after each unlock.

### Pairing with Cake Wallet

1. Inkan shows the pairing code after the 25 words of a new wallet. Later, tap **Connect to Cake Wallet**, or **Export View Key** under **Settings**.
2. In Cake Wallet, tap the wallet icon at the bottom, then **Restore Wallet**, then **Cupcake App**.
3. Scan the QR code on the iPhone.

The code holds the address, the private view key and a restore height. Whoever scans it can see your incoming payments, but cannot spend.

### Restore height

Cake Wallet looks for payments from the restore height onwards. Payments before it are missing from the balance. Each wallet has its own height, which Inkan stores encrypted with the keys and puts in the pairing code.

- **A new wallet** gets the height that was set when the app was built.
- **An imported wallet** needs a height or a date from you. Inkan does not continue without one. Enter a block height in digits, or the date the wallet was created as `YYYY-MM-DD`. For a date, Inkan works out the height without a network connection and goes back another 30 days to be safe.

If you do not know the date, enter one that is certainly early enough. That only makes the scan longer. `0` scans the whole chain. The height cannot be changed in Inkan afterwards; you can change it in Cake Wallet.

### Syncing

Cake Wallet cannot tell which outputs are spent until it has key images from Inkan.

1. In Cake Wallet, open **Settings**, then **Resync device**, and choose **Outputs (all)**.
2. In Inkan, tap **Sync with Cake Wallet**, then **Import Outputs**, and scan the code.
3. In Inkan, tap **Export Key Images**, and scan that code with Cake Wallet. The button works only after step 2.

Inkan forgets the outputs when it locks. After every unlock, scan **Outputs (all)** again before you export key images or sign. If you choose another kind of outputs then, Inkan refuses the code and says so.

The first code you scan soon after an unlock can take several seconds longer, because Inkan is then still preparing the wallet. The screen shows that it is working.

### Signing a transaction

1. After an unlock, scan the outputs first. In Cake Wallet, open **Settings**, then **Resync device**, and choose **Outputs (all)**. In Inkan, tap **Sign Transaction** and scan that code. Inkan shows key images. Scan those with Cake Wallet, then tap **Continue**.
2. In Cake Wallet, prepare the transaction. It shows an animated QR code. Scan it with Inkan.
3. Check the recipient, the payment ID, the amount and the fee. Inkan shows the whole address. Compare all of it with the address from the person you are paying, not with Cake Wallet's screen. If anything differs, tap **Reject**.
4. Tap **Sign & Seal**, or **Reject**.
5. Scan the QR code on the iPhone with Cake Wallet, which broadcasts the transaction.

If Inkan cannot sign a transaction, it says why. After a failed attempt, scan the transaction again. If Inkan says that it needs the outputs again, start at step 1.

#### Payment IDs and integrated addresses

Exchanges and shops use a payment ID to tell whose payment it is. If the transaction has one, Inkan shows it under the address. If you were given a payment ID and Inkan shows none, or another one, tap **Reject**: your payment may not be credited to you.

An integrated address contains a payment ID. It has 106 characters, where a normal address has 95. Inkan shows it as the standard address and the payment ID, so it looks different from what you were given. **Do not compare only the parts that look alike**: a changed address can match those. Ask the payee for the standard address and the 16-digit payment ID, and compare all of both. If you cannot get them, tap **Reject**.

Current wallets ignore payment IDs of 64 digits, and Inkan says so when it shows one. Ask the payee for another way to mark your payment.

## Security

- **Air gap.** Inkan makes no network calls. It takes data in through the camera and gives it out on the screen. The libraries it links contain network code, which Inkan does not use. The phone's radios are up to you: keep [Airplane Mode](#before-you-make-a-wallet-turn-on-airplane-mode) on.
- **Encryption.** The passphrase goes through PBKDF2-SHA256 with 600,000 iterations. The seed and the keys are encrypted with AES-256-CBC and authenticated with HMAC-SHA256, each with its own key.
- **Wrong passphrases.** The fourth wrong passphrase starts a delay of 30 seconds, and later ones wait 1, 5, 15, 30 and 60 minutes. The tenth wipes the wallet. The counter is encrypted with a random key in the phone's Keychain. If someone changes the counter's file, that counts as ten failures and wipes the wallet. If the file is there but its key is gone from the Keychain, nothing is wiped: Inkan accepts no passphrase for an hour, says so, and then counts from zero. Deleting the file resets the count at once, and so does putting back an older copy of it, so the limit does not stop someone who can write to the phone's files. An attempt is counted before the passphrase is checked, and taken back if it was right. If the app is stopped in between, the attempt stays counted until you next unlock.
- **Changing the passphrase.** The change takes effect all at once. If iOS ends the app just after that, before the message **Passphrase Changed** appears, the new passphrase applies and you have not been told. If a change was interrupted and the old passphrase does not work, try the new one.
- **Locking.** When Inkan goes to the background, it closes the wallet. It asks for the passphrase when you come back. While there is a code to scan or the 25 words to copy down, and while Inkan unlocks or signs, the phone does not lock by itself, for 10 minutes at most.
- **Signing.** Inkan signs only the transaction it has shown. Monero, from version 0.18.5.3 on, also checks at signing time that the address and the amount shown match the ones signed. A test in the repository checks this with a forged transaction and the simulator's build of the library: Monero refuses to sign it.
- **Payment IDs.** Inkan refuses a payment ID that looks like the one you were given but would not reach the payee. It cannot see a payment ID that a tampered transaction hides behind other data. It then shows none, and the payee's wallet does not see it either.

What it does not protect against:

- The iPhone 4 has no Secure Enclave. Someone who copies the encrypted wallet from the phone can try passphrases on another computer, without the delays and the wipe. Only the strength of the passphrase helps then.
- iOS 7.1.2 no longer gets security updates, and a jailbreak removes some of its protections.
- Anyone who finds the paper with the 25 words has the wallet.

## How it is built

```
Cake Wallet  <-- animated QR codes (bc-ur) -->  Inkan on the iPhone 4
                                                 |- Screens (Objective-C, UIKit)
                                                 |- Monero (monero_c, linked statically)
                                                 |- QR codes (CoreImage, AVFoundation, bc-ur)
                                                 `- Encrypted storage (CommonCrypto)
```

- [Diagrams](docs/diagrams/inkan-architecture.drawio)
- [CLAUDE.md](CLAUDE.md), the development guide

## Licence

Inkan's own code is under the [MIT licence](LICENSE). The app also contains software under other licences, among them the LGPL and the Mozilla Public License. [THIRD-PARTY-NOTICES](THIRD-PARTY-NOTICES) lists it all. In this repository, these files are not under the MIT licence:

- the patches in `Inkan/Scripts/patches/`, each under the licence of the component it changes
- the two headers in `Inkan/Libraries/build/include/`, which come from monero_c (LGPL-3.0)
- `Inkan/Inkan/Crypto/INKEnglishWords.h`, Monero's word list (BSD-3-Clause)
