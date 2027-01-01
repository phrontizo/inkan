// Checks what patches/monero/0005-change-address.patch says of signing: wallet2
// looks again, at the start of sign_tx(), where the change goes. The app signs only
// a transaction that it has loaded, and loading refuses the same ones. The tests of
// the app therefore never get to the second check.
//
// Run it after a change of the monero_c pin or of that patch, once
// build-monero-c-sim.sh has built the libraries; no test covers this. It prints "ok"
// and returns 0, or says what is wrong. Compile, link and run it as the head of
// make-unsigned-tx-fixtures.cpp says. The seed is the published test seed, and the
// output that is spent exists on no chain.
#define INK_NO_MAIN
#include "make-output-fixtures.cpp"

// Why a wallet of the test seed does not sign, or an empty string if it does.
static std::string refusal(const crypto::secret_key &spend, Index change) {
    wallet2 signer(MAINNET, 1, true);
    signer.generate("", "", spend, true, false, false);
    signer.set_subaddress_lookahead(51, 200); // so that every address below is in its table
    const Output in = receive({0, 0}, XMR);
    wallet2::unsigned_tx_set set = tx_set(in, 0, change, {in});
    std::vector<wallet2::pending_tx> txs;
    wallet2::signed_tx_set signed_txs;
    try {
        return signer.sign_tx(set, txs, signed_txs) ? "" : "no reason given";
    } catch (const std::exception &e) {
        return e.what();
    }
}

int main() {
    const crypto::secret_key spend = make_wallets();
    int failures = 0;
    for (Index change : {Index{0, 0}, Index{1, 0}, Index{49, 0}}) {
        const std::string reason = refusal(spend, change);
        if (reason.empty()) continue;
        failures++;
        printf("change to (%u,%u) is not signed: %s\n", change.major, change.minor, reason.c_str());
    }
    for (Index change : {Index{0, 7}, Index{1, 1}, Index{50, 0}}) {
        const std::string reason = refusal(spend, change);
        if (reason.find("change does not go to the main address") != std::string::npos) continue;
        failures++;
        printf("change to (%u,%u): %s\n", change.major, change.minor, reason.empty() ? "signed" : reason.c_str());
    }
    if (!failures) puts("ok");
    return failures ? 1 : 0;
}
