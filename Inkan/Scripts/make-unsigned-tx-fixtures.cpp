// Makes the unsigned transactions in InkanTests/INKUnsignedTxFixtures.h.
//
// Prints ur:xmr-txunsigned/ codes that the wallet of the published 25-word test
// seed (kINKTestValidSeed in the tests) accepts, and in the first case signs. The
// output they spend does not exist on any chain: its key is worked out here from
// that seed, and the other ring members are random. No secret is involved.
//
// Needs the build tree that build-monero-c-sim.sh leaves in the submodule (B):
//   compile with the CXX_DEFINES and CXX_INCLUDES of
//     $B/monero_build/src/wallet/api/CMakeFiles/obj_wallet_api.dir/flags.make
//     with contrib/depends/aarch64-apple-ios-simulator/include of the submodule,
//     and -std=c++17 -target arm64-apple-ios15.0-simulator;
//   link with every .a in $B/CMakeFiles/monero_wallet2_api_c.dir/link.txt and
//     the Foundation and IOKit frameworks;
//   run with `xcrun simctl spawn`. Each run gives different codes, and pays
//     another recipient unless it is given an address.
#include "wallet/wallet2.h"
#include "mnemonics/electrum-words.h"
#include "bc-ur/src/bc-ur.hpp"
#include <cstdio>

using namespace cryptonote;
using tools::wallet2;

static const char *SEED = "washing thirsty occur lectures tuesday fainted toxic adapt "
    "abnormal memoir nylon mostly building shrugged online ember northern "
    "ruby woes dauntless boil family illness inroads northern";

static std::string encode(const std::string &blob) {
    ur::ByteVector cbor;
    ur::CborLite::encodeBytes(cbor, ur::string_to_bytes(blob));
    return ur::UREncoder(ur::UR("xmr-txunsigned", cbor), 1 << 20).next_part();
}

int main(int argc, char **argv) {
    crypto::secret_key spend;
    std::string language;
    if (!crypto::ElectrumWords::words_to_bytes(SEED, spend, language)) return 1;
    wallet2 wallet(MAINNET, 1, true);
    wallet.generate("", "", spend, true, false, false);
    const account_keys &keys = wallet.get_account().get_keys();

    // The output being spent: the first output of an invented transaction.
    const uint64_t in = 1000000000000ull, out = 900000000000ull;
    keypair tx = keypair::generate(hw::get_device("default"));
    crypto::key_derivation derivation;
    crypto::public_key onetime;
    crypto::generate_key_derivation(tx.pub, keys.m_view_secret_key, derivation);
    crypto::derive_public_key(derivation, 0, keys.m_account_address.m_spend_public_key, onetime);

    wallet2::tx_construction_data c{};
    tx_source_entry source{};
    for (uint64_t i = 0; i < 16; i++) {
        rct::ctkey member{rct::pkGen(), rct::pkGen()};
        if (i == 3) member = rct::ctkey{rct::pk2rct(onetime), rct::commit(in, rct::identity())};
        source.outputs.push_back({1000 + i, member});
    }
    source.real_output = 3;
    source.real_out_tx_key = tx.pub;
    source.real_output_in_tx_index = 0;
    source.amount = in;
    source.rct = true;
    source.mask = rct::identity();
    c.sources.push_back(source);
    c.selected_transfers.push_back(0);

    account_base other;
    other.generate();
    address_parse_info recipient{};
    recipient.address = other.get_keys().m_account_address;
    if (argc > 1 && !get_account_address_from_str(recipient, MAINNET, argv[1])) return 1;
    tx_destination_entry to(out, recipient.address, recipient.is_subaddress);
    to.original = get_account_address_as_str(MAINNET, recipient.is_subaddress, recipient.address);
    account_base dummy;
    dummy.generate();
    c.change_dts = tx_destination_entry(0, dummy.get_keys().m_account_address, false);
    c.dests = {to};
    c.splitted_dsts = {to, c.change_dts};
    c.use_rct = true;
    c.use_view_tags = true;
    c.construction_flags = 3;
    c.rct_config = {rct::RangeProofPaddedBulletproof, 4};
    c.subaddr_account = 0;
    c.subaddr_indices.insert(0);

    wallet2::exported_transfer_details spent{};
    spent.m_pubkey = onetime;
    spent.m_internal_output_index = 0;
    spent.m_global_output_index = 1003;
    spent.m_tx_pubkey = tx.pub;
    spent.m_flags.m_rct = 1;
    spent.m_amount = in;

    // Unless told otherwise, the set carries the output it spends, as a hot
    // wallet does until it has the key image of that output.
    auto print = [&](const char *name, std::vector<wallet2::tx_construction_data> txes, bool with_output = true) {
        wallet2::unsigned_tx_set set;
        set.txes = txes;
        std::vector<wallet2::exported_transfer_details> transfers;
        if (with_output) transfers.push_back(spent);
        set.new_transfers = std::make_tuple(uint64_t(with_output ? 0 : 1), uint64_t(1), transfers);
        std::ostringstream oss;
        binary_archive<true> ar(oss);
        if (!::serialization::serialize(ar, set)) exit(2);
        printf("%s %s\n", name, encode(std::string("Monero unsigned tx set\005") + wallet.encrypt_with_view_secret_key(oss.str())).c_str());
    };
    printf("wallet %s\nrecipient %s\n", wallet.get_account().get_public_address_str(MAINNET).c_str(), to.original.c_str());
    print("signable", {c});

    // As above, but the ring holds another output key than the wallet's: signing fails.
    auto unsignable = c;
    unsignable.sources[0].outputs[3].second.dest = rct::pkGen();
    print("unsignable", {unsignable});

    // Hostile. The recipient that is shown is not the one that would be paid:
    // Monero 0.18.5.3 and later compare the two when they sign.
    {
        auto other_recipient = c;
        account_base thief;
        thief.generate();
        other_recipient.splitted_dsts[0].addr = thief.get_keys().m_account_address;
        other_recipient.splitted_dsts[0].original =
            get_account_address_as_str(MAINNET, false, other_recipient.splitted_dsts[0].addr);
        print("other_recipient", {other_recipient});
    }

    // Leaves out the output it spends, as a hot wallet that has its key image
    // does: it can be signed only by a wallet that has imported that output.
    print("without_output", {c}, false);

    // As a hot wallet makes them: a view-only wallet constructs the transaction,
    // which encrypts a short payment ID or adds an encrypted dummy, and exports
    // it with wallet2::dump_tx_to_str.
    wallet2 hot(MAINNET, 1, true);
    hot.generate("", "", keys.m_account_address, keys.m_view_secret_key, false);
    hot.import_outputs(std::make_tuple(uint64_t(0), uint64_t(1), std::vector<wallet2::exported_transfer_details>{spent}));
    auto print_exported = [&](const char *name, const std::string &extra_nonce) {
        wallet2::pending_tx ptx{};
        wallet2::tx_construction_data d = c;
        if (!extra_nonce.empty() && !add_extra_nonce_to_tx_extra(d.extra, extra_nonce)) exit(3);
        const account_keys &hot_keys = hot.get_account().get_keys();
        std::unordered_map<crypto::public_key, subaddress_index> subaddresses;
        subaddresses[hot_keys.m_account_address.m_spend_public_key] = {0, 0};
        if (!construct_tx_and_get_tx_key(hot_keys, subaddresses, d.sources, d.splitted_dsts, d.change_dts.addr,
                d.extra, ptx.tx, ptx.tx_key, ptx.additional_tx_keys, d.use_rct, d.rct_config, d.use_view_tags)) exit(4);
        ptx.dests = d.dests;
        ptx.change_dts = d.change_dts;
        ptx.selected_transfers = d.selected_transfers;
        ptx.construction_data = d;
        const std::string blob = hot.dump_tx_to_str({ptx});
        if (blob.empty()) exit(5);
        printf("%s %s\n", name, encode(blob).c_str());
    };
    auto short_id = [](const char *hex) {
        crypto::hash8 id;
        if (!wallet2::parse_short_payment_id(hex, id)) exit(6);
        std::string extra_nonce;
        set_encrypted_payment_id_to_tx_extra_nonce(extra_nonce, id);
        return extra_nonce;
    };
    auto long_id = [](const char *hex) {
        crypto::hash id;
        if (!wallet2::parse_long_payment_id(hex, id)) exit(7);
        std::string extra_nonce;
        set_payment_id_to_tx_extra_nonce(extra_nonce, id);
        return extra_nonce;
    };
    print_exported("no_id", "");
    print_exported("short_id", short_id("1a2b3c4d5e6f7000"));
    print_exported("long_id", long_id("0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab0000"));

    // Pays 0.5 and 0.4 XMR to two recipients. Genuine, but Inkan shows and signs
    // only one recipient, so it refuses it.
    {
        const auto single = c;
        account_base second;
        second.generate();
        tx_destination_entry more(400000000000ull, second.get_keys().m_account_address, false);
        more.original = get_account_address_as_str(MAINNET, false, more.addr);
        c.dests[0].amount = c.splitted_dsts[0].amount = out - more.amount;
        c.dests.push_back(more);
        c.splitted_dsts.insert(c.splitted_dsts.begin() + 1, more);
        print_exported("two_recipients", "");
        c = single;
    }

    // Hostile. Inkan refuses both.
    // A long ID that monero_c reports with the same 64 digits as "short_id".
    print_exported("long_id_like_short", long_id("1a2b3c4d5e6f7000000000000000000000000000000000000000000000000000"));
    // The recipient's keys flagged as a subaddress, which cannot have a short ID.
    {
        const auto standard = c;
        for (auto *entry : {&c.dests[0], &c.splitted_dsts[0]}) {
            entry->is_subaddress = true;
            entry->original = get_account_address_as_str(MAINNET, true, entry->addr);
        }
        printf("subaddress %s\n", c.dests[0].original.c_str());
        print_exported("subaddress_short_id", short_id("1a2b3c4d5e6f7000"));
        c = standard;
    }

    print("two_transactions", {c, c});
    print("no_transactions", {});
    return 0;
}
