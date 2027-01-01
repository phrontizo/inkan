#!/bin/bash
#
# Deploy Inkan.app to a jailbroken iPhone 4 over USB
#
# Prerequisites:
#   - iPhone jailbroken with Lyncis, OpenSSH installed via Cydia
#   - libimobiledevice installed: brew install libimobiledevice
#   - ldid installed: brew install ldid
#   - iPhone connected via USB cable
#
# Default SSH password for jailbroken iOS, for root and for mobile: alpine.
# Change both (README.md, "Passwords").
#
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
APP_DIR="$REPO_ROOT/Inkan/build/Inkan.app"

if [ ! -d "$APP_DIR" ]; then
    echo "ERROR: Inkan.app not found at $APP_DIR"
    echo "Run build-app.sh first."
    exit 1
fi

echo "=== Deploying Inkan to iPhone 4 ==="

# Step 1: Sign the binary with ldid
echo "--- Signing binary with ldid ---"
if ! command -v ldid &> /dev/null; then
    echo "Installing ldid..."
    brew install ldid
fi
# The Keychain needs a group to keep the device key in, and finds the key only
# under the same one. Under another group it would refuse every passphrase for an
# hour and lose the count of wrong ones, and once more when it is signed with this
# group again. A version before 1.1 would then wipe the wallet.
ldid -S"$SCRIPT_DIR/Inkan.entitlements" "$APP_DIR/Inkan"
SIGNED_WITH="$(ldid -e "$APP_DIR/Inkan")"
for KEY in application-identifier keychain-access-groups; do
    if [[ "$SIGNED_WITH" != *"<key>$KEY</key>"* ]]; then
        echo "ERROR: the signed binary has no $KEY. Nothing was copied."
        exit 1
    fi
done
echo "Signed."

# Step 2: Start USB tunnel
echo "--- Starting USB tunnel ---"
# Stop an earlier tunnel, but nothing else that uses the port
EARLIER="$(lsof -t -a -c iproxy -iTCP:2222 -sTCP:LISTEN || true)"
if [ -n "$EARLIER" ]; then
    kill $EARLIER 2>/dev/null || true
    sleep 1
fi
if [ -n "$(lsof -t -iTCP:2222 -sTCP:LISTEN || true)" ]; then
    echo "ERROR: port 2222 is in use by another program. Stop it, then try again."
    exit 1
fi
iproxy 2222 22 &
IPROXY_PID=$!
trap 'kill "$IPROXY_PID" 2>/dev/null || true' EXIT
sleep 2

# iPhone 4 regenerates SSH host keys on restore, so we disable strict host key
# checking for the local iproxy USB tunnel. This is safe because the connection
# runs over USB (not a network), so MITM is not a concern.
#
# Connecting to the phone's old OpenSSH needs ssh-rsa keys and a SHA-1 key
# exchange, which current macOS does not offer unless told to.
SSH_OPTIONS=(
    -o StrictHostKeyChecking=no
    -o HostKeyAlgorithms=+ssh-rsa
    -o PubkeyAcceptedAlgorithms=+ssh-rsa
    -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
)

# Step 3: Copy the app beside the old one, and replace that only once the copy
# is complete. Nothing outside /Applications is named here: the wallet is in
# another place and must stay.
echo "--- Copying Inkan.app to device ---"
echo "(ssh asks for the password of root. After the jailbreak it is: alpine)"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "rm -rf /Applications/.Inkan.new"
# -O: the phone's old sftp-server refuses a destination that does not exist yet.
scp -O -P 2222 "${SSH_OPTIONS[@]}" -r "$APP_DIR" root@localhost:/Applications/.Inkan.new

echo "--- Replacing the app ---"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "chmod -R 755 /Applications/.Inkan.new \
&& chown -R root:wheel /Applications/.Inkan.new \
&& test -s /Applications/.Inkan.new/Inkan \
&& { killall Inkan || true; } \
&& rm -rf /Applications/Inkan.app \
&& mv /Applications/.Inkan.new /Applications/Inkan.app"

echo "--- Refreshing UI cache ---"
ssh -p 2222 "${SSH_OPTIONS[@]}" root@localhost "su -c uicache mobile" || true

echo ""
echo "=== Done ==="
echo "Inkan should now appear on your home screen."
echo "If it doesn't, try rebooting the device."
echo ""
echo "If root or mobile still has the password alpine, change both now, with passwd on the"
echo "phone: README.md, \"Passwords\". When you need OpenSSH no more, remove it in Cydia."
