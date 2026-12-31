// Checks what patches/monero/0003-open-without-a-file.patch says of the two values
// that a wallet without a file gets in another way: its genesis block, made without
// looking for the nonce, and the key of the ring database, made only when something
// asks for it. Both must be those of a wallet with a file, on every network.
//
// Run it after a change of the monero_c pin, once build-monero-c-sim.sh has built
// the libraries; no test covers this. It prints "ok" and returns 0, or says what
// differs. Compile, link and run it as the head of make-unsigned-tx-fixtures.cpp
// says, with -Xclang -fno-access-control added when compiling. The seed is the
// published test seed; the wallets with a file are removed again.
#include "wallet/wallet2.h"
#include "mnemonics/electrum-words.h"
#include <boost/filesystem.hpp>
#include <cstdio>

using namespace cryptonote;
using tools::wallet2;

static const char *SEED = "washing thirsty occur lectures tuesday fainted toxic adapt "
    "abnormal memoir nylon mostly building shrugged online ember northern "
    "ruby woes dauntless boil family illness inroads northern";

static const char *MAINNET_GENESIS = "418015bb9ae982a1975da7d79277c2705727a56894ba0fb246adaabb1f4632e3";

static int failures = 0;

static void check(bool holds, network_type network, const char *what) {
    if (holds) return;
    failures++;
    printf("network %d: %s\n", (int)network, what);
}

int main() {
    crypto::secret_key spend;
    std::string language;
    if (!crypto::ElectrumWords::words_to_bytes(SEED, spend, language)) return 2;
    const boost::filesystem::path directory =
        boost::filesystem::temp_directory_path() / boost::filesystem::unique_path("inkan-check-%%%%%%%%%%%%");
    if (!boost::filesystem::create_directory(directory)) return 2;

    for (network_type network : {MAINNET, TESTNET, STAGENET}) {
        wallet2 without(network, 1, true), with(network, 1, true);
        without.generate("", "", spend, true, false, false);
        with.generate((directory / std::to_string(network)).string(), "password", spend, true, false, false);

        check(without.m_made_without_file && !with.m_made_without_file, network, "the patch is not in effect");
        block a, b;
        without.generate_genesis(a);
        with.generate_genesis(b);
        check(block_to_blob(a) == block_to_blob(b), network, "the genesis blocks differ");
        check(without.m_blockchain.size() == 1 && with.m_blockchain.size() == 1
            && without.m_blockchain[0] == get_block_hash(a) && with.m_blockchain[0] == get_block_hash(b),
            network, "a wallet does not start with its genesis block");
        if (network == MAINNET) {
            check(epee::string_tools::pod_to_hex(get_block_hash(a)) == MAINNET_GENESIS, network, "not Monero's genesis block");
        }

        check(!without.m_ringdb_key && with.m_ringdb_key, network, "the ring database keys are not made when expected");
        const crypto::chacha_key late = without.get_ringdb_key(), early = with.get_ringdb_key();
        check(memcmp(late.data(), early.data(), sizeof(late)) == 0, network, "the ring database keys differ");
    }
    boost::filesystem::remove_all(directory);
    if (!failures) puts("ok");
    return failures ? 1 : 0;
}
