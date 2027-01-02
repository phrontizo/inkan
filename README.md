# Inkan 印鑑

Inkan is an air-gapped Monero signer for a jailbroken iPhone 4. It keeps the private spend key on the phone and exchanges data with [Cake Wallet](https://cakewallet.com) through animated QR codes. Cake Wallet holds a view-only copy of the wallet: it shows the balance, prepares transactions and broadcasts them. Inkan signs them.

## Status

- **Version 1.0 works on a real phone.** On 31 December 2026 a wallet created in it on an iPhone 4 (iOS 7.1.2) signed a real payment. Cake Wallet sent it, and the Monero network confirmed it. Importing a wallet from its 25 words has been tried on the phone as well.
- **This is version 1.1.** It changes how wrong passphrases are counted, how QR codes are read, when Inkan locks, and the Monero library. On 1 January 2027 it replaced version 1.0 on the same phone. It opened the wallet that was there, counted wrong passphrases, synced with Cake Wallet, locked after five minutes, and signed a real payment. Cake Wallet sent it, and the Monero network confirmed it.
- **You can download it** as a [package](#download-the-package) that GitHub's computers built. On 2 January 2027 that package was installed on the same phone. It opened the wallet that was there, went on counting wrong passphrases and synced with Cake Wallet.
- Inkan has been tried on one phone, with few payments. Start with a small amount, and keep your 25 words on paper.
- Nobody has audited the code.
- The [roadmap](todo.md) lists ideas for later versions.

## What it does

- Creates a Monero wallet, or imports one from its 25-word seed and a restore height or creation date.
- Pairs with Cake Wallet, which treats Inkan as a Cupcake device.
- Imports outputs from Cake Wallet and exports key images to it, so that Cake Wallet can show the right balance.
- Shows a transaction's whole recipient address, its payment ID if it has one, the amount and the fee, and signs it if you agree. A transaction must pay exactly one recipient; Inkan refuses anything else.
- Encrypts the seed and the keys with your passphrase, and wipes them after 10 wrong passphrases.
- Locks when it goes to the background, and after 5 minutes without a touch.

## Requirements

### Phone

- iPhone 4 (armv7) with iOS 7.1.2
- Jailbroken with [Lyncis](https://lyncisjb.com) or Pangu
- OpenSSH from Cydia, to copy the app to the phone

### Mac

To install the package, a Mac needs [Homebrew](https://brew.sh) and two programs from it: `brew install libimobiledevice gh`. The first brings `iproxy`, which reaches the phone over USB. The second is GitHub's own program, which checks where the package comes from.

To build Inkan yourself:

- A current Xcode. Its compiler builds everything. Last used: Xcode 27.3.
- Xcode 13.4.1, for its linker and its iOS 15.5 SDK (see step 1 below)
- Python 3
- Go, to build the libraries: `brew install go`
- XcodeGen, for the simulator tests: `brew install xcodegen`
- `ldid` and `libimobiledevice`, to sign the app and copy it to the phone (the tests of the build scripts need `ldid` too): `brew install ldid libimobiledevice`

## Building

You can skip this if you install the [package](#download-the-package).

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
- `archive-manifest.sh write` records the hashes of these libraries in `Inkan/Libraries/archives.sha256`. `build-app.sh` checks every library it links against that file, so that none changes unnoticed. The public repository has no such file: the hashes depend on the folder the libraries were built in, so yours are of use only in your checkout. Two builds in the same folder, with the same Xcode and SDK, give the same libraries; we have checked this on one Mac.
- `build-monero-c-sim.sh` builds the same library for the simulator. That takes hours the first time too. Only the tests need it, not the app on the phone.

| To | you need |
| --- | --- |
| build the app | `build-monero-c.sh`, then `archive-manifest.sh write` |
| run the tests in the simulator | `build-monero-c-sim.sh` |
| run the tests of the build scripts | all three |
| run the tests on the Mac | `build-monero-c.sh` or `build-monero-c-sim.sh` |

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

The first command tests storage, encryption, restore heights and the reading of QR codes on the Mac. The second tests the build scripts. The third runs all the app's tests in the simulator; name a simulator that your Xcode has. Step 3 says which libraries each one needs. The first command needs no library, only the sources of bc-ur, which reads the QR codes; either library build adds them. Without them it runs the other tests, says what is missing and fails.

## Preparing the phone

Steps 1 and 2 depend on other people's websites, and we have not checked lately that they still work as described. Whoever controls those websites, or the network you use, controls the phone from then on. Do steps 1 to 4 on a network you trust, never on a public Wi-Fi, and finish them before you make or import a wallet.

1. **Install certificates.** In Safari on the iPhone, open `http://tlsroot.litten.ca`. Tap **Signed iOS Bundle (iOS 5+)**, then **Install** three times, then **Done**.
2. **Jailbreak.** In Safari, open `https://lyncisjb.com` and tap **Jailbreak**. If Safari crashes, try again; it can take a few attempts. When it works, Cydia appears on the home screen.
3. **Install OpenSSH.** Open **Cydia**, search for **OpenSSH** and install it.
4. **Change both SSH passwords**, that of `root` and that of `mobile`. Do it straight after step 3: see [Passwords](#passwords).
5. **Set a lock code with letters.** Under **Settings**, **Passcode**, turn off **Simple Passcode** and choose a code of at least 8 letters and digits. Inkan asks iOS to tie the wallet's files to this code; we have [not yet checked](#security) on the phone that it does. Without a code, or with four digits, somebody who has the phone can copy them after a restart with other software. The code does not replace Inkan's passphrase.
6. **Let the phone lock soon.** Under **Settings**, **General**, **Auto-Lock**, choose 1 or 2 minutes. When the phone locks, Inkan locks too.

### Passwords

OpenSSH lets two users in, `root` and `mobile`. Both start with the password `alpine`, and everybody knows it. Inkan runs as `mobile`, and the wallet's files belong to that user. Somebody who gets in as `mobile` can copy the encrypted wallet and try passphrases on another computer, or delete the counter of wrong passphrases. As `root` they can also replace Inkan with an altered copy. They can get in over the USB cable, and over Wi-Fi while it is on.

Connect the iPhone to the Mac by USB, then:

```bash
iproxy 2222 22 &
ssh -t -p 2222 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa \
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1 \
    root@localhost "passwd; passwd mobile"
```

The first `passwd` changes the password of `root`, the second that of `mobile`. Choose two long passwords, different from each other and from Inkan's passphrase. Then run the `ssh` line again with `mobile@localhost` and without the last part in quotation marks, and enter `alpine`: the phone must refuse it. The commands have been used on an iPhone 4, but nobody has checked there that it then refuses `alpine`.

## Installing the app

**Do not install an older version of Inkan over a wallet that a newer one has saved.** The older version may not know the format of the files. It then counts even the right passphrase as wrong, and the tenth attempt erases the wallet. If it has happened, enter nothing, and install the newer version again.

Before you install a new version, make sure that you have the 25 words of your wallet on paper.

Connect the iPhone by USB. There are two ways: download the package, or build Inkan yourself and copy it with `deploy.sh`.

### Download the package

First [prepare the phone](#preparing-the-phone) and change both passwords. If there is a wallet on the phone, have its 25 words on paper, and do not install an older version than the one that saved it.

Each [release](https://github.com/phrontizo/inkan/releases) has a package that GitHub's computers built from this repository. Two of them build the app from nothing, and there is a release only if both get the same one.

**1. Download** the `.deb` file and the `.deb.sha256` file beside it. In Terminal, go to the folder they are in, for example with `cd ~/Downloads`.

**2. Check the package** before you install it. `gh` needs a GitHub account: run `gh auth login` once.

```bash
shasum -a 256 -c com.phrontizo.inkan_1.1_iphoneos-arm.deb.sha256
gh attestation verify com.phrontizo.inkan_1.1_iphoneos-arm.deb --repo phrontizo/inkan \
    --signer-workflow phrontizo/inkan/.github/workflows/release.yml --source-ref refs/tags/v1.1
```

- The first command shows only that the download is complete. Somebody who replaced the package could replace the checksum too.
- The second shows that this repository's workflow made the package from the tag `v1.1`. If it reports an error, do not install the package.

Neither shows that the code is good, nor that GitHub's computers did what they were told. To check the second, [build it again and compare](#build-it-again-and-compare). Nobody has audited the code.

**3. Install it.** The phone's SSH server is old, and connecting to it needs algorithms that a current macOS does not offer by default. `SSH_OPTIONS` turns them on.

```bash
SSH_OPTIONS=(
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedAlgorithms=+ssh-rsa
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
)
iproxy 2222 22 &
sleep 2
scp -O -P 2222 "${SSH_OPTIONS[@]}" com.phrontizo.inkan_1.1_iphoneos-arm.deb root@localhost:/var/root/
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "dpkg -i /var/root/com.phrontizo.inkan_1.1_iphoneos-arm.deb; rm /var/root/com.phrontizo.inkan_1.1_iphoneos-arm.deb"
```

If `iproxy` says that the address is already in use, the one you started under [Passwords](#passwords) is still running, and you can go on. `scp` and `ssh` ask for the password of `root`. `dpkg` came with Cydia. If it worked, its last line is `Setting up com.phrontizo.inkan (1.1) ...`, and Inkan is on the home screen. If Inkan was running, it has been ended. **Before you make or import a wallet, [turn on Airplane Mode](#before-you-make-a-wallet-turn-on-airplane-mode).**

Only `root` can write to `/var/root`. In `/tmp` another program on the phone could change the package before `dpkg` installs it. The last command deletes the package from the phone again.

- **Other versions of iOS.** The package installs only on iOS 7. On any other version `dpkg` refuses it and changes nothing.
- **Older versions.** The package refuses to replace a newer Inkan, and says what to do if you must go back. It compares only the version numbers, so it cannot tell two builds of the same version apart.
- **Together with `deploy.sh`.** You can use either on a phone where you have used the other. `dpkg` does not notice what `deploy.sh` copies: it goes on naming the version of the last package. Once such a copy has been removed, nothing on the phone says which version it was, and an older package is no longer refused.
- **Removing.** With `iproxy` running and `SSH_OPTIONS` set as in step 3, `ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "dpkg -r com.phrontizo.inkan"` removes the app, also one that `deploy.sh` has copied since. If that copy has files that the package did not have, they stay in `/Applications/Inkan.app`, and you can delete that folder by hand. The wallet's encrypted files stay on the phone. To erase them, tap **Wipe Wallet** under **Settings** in Inkan before you remove it.
- **Commands for the phone.** If the package refuses to install, it names commands to run as `root`. The `ssh` line above without its last part in quotation marks opens a shell on the phone for them.
- **After `dpkg --purge`.** `dpkg` then no longer knows which version you had, and an older package is not refused. Do not install one while the wallet is on the phone: it may count the right passphrase as wrong, and the tenth attempt then erases the wallet.

### Copy your own build with `deploy.sh`

`deploy.sh` has installed the app on an iPhone 4 with iOS 7.1.2. The commands under it do the same, but nobody has tried them as written.

```bash
./Inkan/Scripts/deploy.sh
```

The script signs the binary with `ldid`, opens an SSH tunnel over USB with `iproxy`, copies the app to `/Applications/`, sets its permissions and refreshes the home screen. The old app stays until the copy is complete. If an earlier `iproxy` still uses port 2222 on the Mac, the script stops it. If another program uses the port, the script says so and ends. The script does not touch wallet data. At the end it reminds you of the two [passwords](#passwords).

By hand, in one terminal window. `SSH_OPTIONS` is the same as above. `deploy.sh` sets it too. `ldid -e` must show `application-identifier` and `keychain-access-groups`; if it does not, stop there.

```bash
SSH_OPTIONS=(
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedAlgorithms=+ssh-rsa
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
)
ldid -SInkan/Scripts/Inkan.entitlements Inkan/build/Inkan.app/Inkan
ldid -e Inkan/build/Inkan.app/Inkan
iproxy 2222 22 &
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "rm -rf /Applications/.Inkan.new"
scp -O -P 2222 "${SSH_OPTIONS[@]}" -r Inkan/build/Inkan.app root@localhost:/Applications/.Inkan.new
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "chmod -R 755 /Applications/.Inkan.new && chown -R root:wheel /Applications/.Inkan.new && test -s /Applications/.Inkan.new/Inkan && { killall Inkan || true; } && rm -rf /Applications/Inkan.app && mv /Applications/.Inkan.new /Applications/Inkan.app"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "su -c uicache mobile"
```

### Make the package yourself

`make-deb.py` makes a package from the app that `build-app.sh` has built:

```bash
python3 Inkan/Scripts/make-deb.py --output Inkan/build
```

This writes `com.phrontizo.inkan_1.1_iphoneos-arm.deb` to `Inkan/build`, and a file with its SHA-256 checksum. The number is Inkan's version. The app in the package is signed as `deploy.sh` signs it. Go to that folder with `cd Inkan/build`, and install the package as in step 3 of [Download the package](#download-the-package).

Do not publish a package that you have made on your own Mac: like the app, it can contain your user name. `make-deb.py` warns you if it finds the path of your home folder in it.

### Build it again and compare

If you build the released version yourself and get the same app, you know that GitHub built it from this source. Step 5 compares the package itself. **Nobody has tried these steps as written yet.** The libraries contain the names of the folders they were built in, so you need the same folders as on GitHub's Macs:

1. Make a user named `runner` on a Mac, as an administrator, and log in as that user. This user needs Go and `ldid` too, see [Mac](#mac). If Terminal does not find `brew`, run `eval "$(/opt/homebrew/bin/brew shellenv)"` first.
2. Install Xcode 27.3 as `/Applications/Xcode_27.3.app`. Install Xcode 13.4.1 and copy its SDK as in step 1 under [Building](#building). Then put both where GitHub's Macs have them. The linker has to be a link, because a copy does not find its libraries:

   ```bash
   T=~/work/_temp/tools/inkan-toolchain
   mkdir -p $T/ld64-764/bin
   cp -R ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk $T/
   ln -s /Applications/Xcode-13.4.1.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld $T/ld64-764/bin/ld
   ```

3. Get the sources of the release and build them. This takes hours. The build makes commits in its copy of Monero, and git needs a name for them; any will do:

   ```bash
   git clone --branch v1.1 --recursive https://github.com/phrontizo/inkan.git ~/work/inkan/inkan
   cd ~/work/inkan/inkan
   export DEVELOPER_DIR=/Applications/Xcode_27.3.app/Contents/Developer
   export IOS_SDK=~/work/_temp/tools/inkan-toolchain/iPhoneOS15.5.sdk
   export INK_LD=~/work/_temp/tools/inkan-toolchain/ld64-764/bin/ld
   git config --global user.name build
   git config --global user.email build@localhost
   ./Inkan/Scripts/build-monero-c.sh
   ./Inkan/Scripts/archive-manifest.sh write
   ./Inkan/Scripts/build-app.sh
   ```

4. Download `inkan_1.1_unsigned.sha256` from the release and compare. Do it before `deploy.sh`, which changes the app when it signs it:

   ```bash
   shasum -a 256 -c ~/Downloads/inkan_1.1_unsigned.sha256
   ```

   Every line should end in `OK`. The pictures (`Icon*.png`) can differ if your Python compresses in another way. `Inkan` must not.

5. The app in the package should be this one with a signature. To check that, make a package too, unpack both and compare the files:

   ```bash
   python3 Inkan/Scripts/make-deb.py --output Inkan/build
   DEB=com.phrontizo.inkan_1.1_iphoneos-arm.deb
   mkdir -p ~/compare/mine ~/compare/theirs
   for PART in control data; do
       tar -xOf Inkan/build/$DEB $PART.tar.gz | tar -xzf - -C ~/compare/mine
       tar -xOf ~/Downloads/$DEB $PART.tar.gz | tar -xzf - -C ~/compare/theirs
   done
   diff -r ~/compare/mine ~/compare/theirs
   ```

   If `diff` prints nothing, they are the same. Again only the pictures may differ. For version 1.1, the `ldid` from Homebrew (2.1.5) gave the same signed program as the one on GitHub. The two `.deb` files can differ all the same, because another Python may have compressed them.

## Using it

### Before you make a wallet: turn on Airplane Mode

An air gap only works if the phone stays offline. Do this once the app is installed, and before you create or import a wallet:

1. On the iPhone, open **Settings** and turn on **Airplane Mode**.
2. Check that **Wi-Fi** and **Bluetooth** are off as well. Both can be turned on again while Airplane Mode is on.
3. Take out the SIM card, if there is one.

Leave it like this for as long as there is a wallet on the phone. There is one exception, which you can avoid: getting OpenSSH back after you have removed it, see [The USB cable](#the-usb-cable). Inkan needs no connection: everything goes through the camera and the screen. It neither turns Airplane Mode on for you nor warns you when it is off, so look for the aeroplane symbol at the top of the screen before you unlock.

You can still install a new version, because that goes through the USB cable. For the same reason the cable is a way into the phone.

### The USB cable

Airplane Mode does not close the USB cable. A computer at the other end can reach OpenSSH on the phone, and if it knows a password, it can copy the encrypted wallet or replace Inkan.

- **Charge from a wall adapter**, not from a computer.
- **Install from one computer that you trust**, if possible not the one with Cake Wallet. It learns the password of `root`, so malware on it could put an altered Inkan on the phone, which would then get your passphrase and your 25 words. No setting on the phone prevents that.
- **Remove OpenSSH when you do not need it.** In Cydia, open **Installed**, **OpenSSH**, then **Modify**, **Remove**. Without it, `deploy.sh` and `dpkg` over USB do not work either.

To install a new version later, you need OpenSSH again, and Cydia downloads it. Close Inkan, join a Wi-Fi network you trust, install OpenSSH in Cydia, and turn Airplane Mode on again. Before you go on, check that the phone refuses `alpine` for both users, as under [Passwords](#passwords). Afterwards remove OpenSSH again.

Each way has its risk, so choose before you make a wallet:

- **Remove OpenSSH and get it back for a new version.** The phone is then online for a few minutes while the wallet is on it. Whoever controls Cydia's servers or the network could put other software on it in that time, as in [Preparing the phone](#preparing-the-phone). Such software could later read your passphrase and your 25 words.
- **Keep OpenSSH.** The phone never has to go online again, but a computer at the other end of the cable can still reach it. Choose long passwords, and connect the phone to no other computer.

We have not tried on a phone to remove OpenSSH and install it again.

### First start

1. Tap **Create New Wallet** or **Import from Mnemonic**. An import needs the 25 words and a [restore height](#restore-height) or the date the wallet was created. As you type, a word of Monero's English list turns green. A word that is not in the list turns red and is underlined: check it against your paper. Green words can still be the wrong words or in the wrong order. Inkan checks the seed when you tap **Import**. You can type the words; if you paste them, Inkan then empties the clipboard.
2. Choose a passphrase of at least 8 characters. A longer one is better: see [Security](#security).
3. For a new wallet, write the 25 words on paper. Whoever has them has the money. Without them, a lost or broken phone means the money is gone. Until you tap **I've Written It Down**, Inkan reminds you after each unlock. If you leave Inkan, or it locks, before you have finished writing, the words disappear from the screen: unlock, then tap **Settings**, **View Mnemonic Seed**. When you have written them all down, tap **I have them** the next time Inkan reminds you. Do not take a screenshot of them. If you did, delete it in Photos, and also from Recently Deleted if there is such an album.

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

Inkan imports at most 40,000 new subaddresses from one code, about twice what a wallet needs that has used 200 subaddresses in each of 50 accounts. A wallet that needs more, for example one with more than about 200 accounts in use, does not work with Inkan.

There are three more cases in which Inkan refuses the code and says so:

- **A long gap between subaddresses.** Inkan looks 200 subaddresses and 50 accounts beyond the last ones that have received something. If a payment arrived further away, for example on subaddress 250 of an account in which nothing else was used, Inkan does not recognise it.
- **Thousands of mining payouts from P2Pool.** The outputs may need too much of the phone's memory.
- **A very long code.** Inkan reads codes of up to 5,000 parts. Only a wallet with thousands of outputs would need more.

The first code you scan soon after an unlock can take several seconds longer, because Inkan is then still preparing the wallet. The screen shows that it is working.

### Signing a transaction

1. After an unlock, scan the outputs first. In Cake Wallet, open **Settings**, then **Resync device**, and choose **Outputs (all)**. In Inkan, tap **Sign Transaction** and scan that code. Inkan shows key images. Scan those with Cake Wallet, then tap **Continue**.
2. In Cake Wallet, prepare the transaction. It shows an animated QR code. Scan it with Inkan.
3. Check the recipient, the payment ID, the amount and the fee. Inkan shows the whole address. Compare all of it with the address from the person you are paying, not with Cake Wallet's screen. If anything differs, tap **Reject**.
4. Tap **Sign & Seal**, or **Reject**.
5. Scan the QR code on the iPhone with Cake Wallet, which broadcasts the transaction.

A signed transaction can still be sent later, even if Cake Wallet said that sending it failed. Before you sign the same payment again, check that the first one was not sent: ask the payee, or look in a block explorer or another wallet, not only in Cake Wallet. If you sign the same amount to the same address twice before Inkan locks, it warns you on the review screen. If only the address is the same, it says that you have already signed a payment of another amount to it. Inkan does not remember earlier payments after it locks, and it does not notice if the payee has more than one address.

Inkan does not show the change, the part of the money that comes back to you. It signs only if the change goes to the main address of one of the wallet's first 50 accounts. A wallet restored from the 25 words finds it there.

If Inkan cannot sign a transaction, it says why. After a failed attempt, scan the transaction again. If Inkan says that it needs the outputs again, start at step 1.

#### Payment IDs and integrated addresses

Exchanges and shops use a payment ID to tell whose payment it is. If the transaction has one, Inkan shows it under the address. If you were given a payment ID and Inkan shows none, or another one, tap **Reject**: your payment may not be credited to you.

An integrated address contains a payment ID. It has 106 characters, where a normal address has 95. Inkan shows it as the standard address and the payment ID, so it looks different from what you were given. **Do not compare only the parts that look alike**: a changed address can match those. Ask the payee for the standard address and the 16-digit payment ID, and compare all of both. If you cannot get them, tap **Reject**.

Current wallets ignore payment IDs of 64 digits, and Inkan says so when it shows one. Ask the payee for another way to mark your payment.

## Security

- **Air gap.** Inkan makes no network calls. It takes data in through the camera and gives it out on the screen. The libraries it links contain network code, which Inkan does not use. The phone's radios are up to you: keep [Airplane Mode](#before-you-make-a-wallet-turn-on-airplane-mode) on. So is the [USB cable](#the-usb-cable).
- **Random numbers.** Monero's code makes seeds and signatures from random numbers, and what it keeps in memory can lead back to them. Each time Inkan closes a wallet it mixes new random numbers from iOS into that, so that the earlier ones cannot be worked out from the phone's memory.
- **Encryption.** The passphrase goes through PBKDF2-SHA256 with 600,000 iterations. The seed and the keys are encrypted with AES-256-CBC and authenticated with HMAC-SHA256, each with its own key.
- **The phone's lock code.** After a restart, iOS does not give out the wallet's files until the lock code has been entered once. This works only if there is a [lock code](#preparing-the-phone). We have not yet checked it on the phone.
- **Backups of the phone.** Inkan asks iOS to leave the wallet's files out of iTunes and iCloud backups. In a backup they would be one more copy to try passphrases on. The 25 words on paper are the backup.
- **Wrong passphrases.** The fourth wrong passphrase starts a delay of 30 seconds, and later ones wait 1, 5, 15, 30 and 60 minutes. The tenth wipes the wallet. After you unlock, Inkan says how many wrong or interrupted attempts there were before. If an unlock ends before that, because you leave the app, it says so after the next one. The delays do not follow the phone's clock, so setting the clock does not end one. We have not yet checked this on the phone. After a restart of the phone, you have to wait for the last delay once more, from its full length, even if it was over before: after nine wrong passphrases that is an hour. This stops once you have unlocked the wallet. The counter is encrypted with a random key in the phone's Keychain. If its file is damaged or cannot be read, or the key is gone, nothing is wiped: Inkan accepts no passphrase for an hour, says so, and then counts from zero. If the file can be read again within that hour, its count applies. If Inkan can neither read nor replace the file, it goes on refusing and says so: restart the phone, and if that does not help, restore the wallet from the 25 words on another device. Deleting the file resets the count at once, and so does putting back an older copy of it, so the limit does not stop someone who can write to the phone's files. An attempt is counted before the passphrase is checked, and taken back if it was right. If the app is stopped in between, the attempt stays counted until you next unlock.
- **Changing the passphrase.** The change takes effect all at once. If iOS ends the app just after that, before the message **Passphrase Changed** appears, the new passphrase applies and you have not been told. If a change was interrupted and the old passphrase does not work, try the new one. A change does not protect copies made before it: they still open with the old passphrase, and the phone's storage can keep such a copy for a while too. If somebody may know the old passphrase and have the files, make a new wallet and move the money there.
- **Erasing the wallet.** If a file cannot be deleted, Inkan says so and keeps the count of wrong passphrases. It tries again at its next start, or when you next enter a passphrase, if the wallet's main file is gone or there were ten wrong passphrases. Otherwise ask for the wipe again. If the wallet's file is damaged and you have entered the right passphrase, the unlock screen offers **Wipe and import again**. Tap it only if you have the 25 words. Inkan never saves a new wallet over one that is there.
- **Locking.** When Inkan goes to the background, it closes the wallet. It asks for the passphrase when you come back. After 5 minutes without a touch it locks by itself. A transaction that you were reviewing is then dropped, and nothing is signed. While you review it, the phone's own Auto-Lock waits, for 10 minutes at most, so that you have time to compare the address. Inkan's 5 minutes still count: touch the screen now and then. While the camera scans, while there is a code to scan or the 25 words to copy down, and while Inkan unlocks or signs, neither the phone nor Inkan locks, for 10 minutes at most. Then the 5 minutes begin. This includes the 25 words and the first pairing code of a new wallet. Until a new or imported wallet is saved with a passphrase, Inkan does not lock by itself: only the phone's own Auto-Lock hides what is on the screen.
- **Signing.** Inkan signs only the transaction it has shown. Monero, from version 0.18.5.3 on, also checks at signing time that the address and the amount shown match the ones signed. A test in the repository checks this with a forged transaction and the simulator's build of the library: Monero refuses to sign it.
- **Payment IDs.** Inkan refuses a payment ID that looks like the one you were given but would not reach the payee. It cannot see a payment ID that a tampered transaction hides behind other data. It then shows none, and the payee's wallet does not see it either.

What it does not protect against:

- The iPhone 4 has no Secure Enclave. Someone who copies the encrypted wallet from the phone can try passphrases on another computer, without the delays and the wipe. Only the strength of the passphrase helps then.
- iOS 7.1.2 no longer gets security updates, and a jailbreak removes some of its protections.
- A computer on the USB cable that knows a password of the phone, above all the one you install from, can replace Inkan or copy the encrypted wallet. See [The USB cable](#the-usb-cable).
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
