// Prints InkanTests/INKOutputFixtures.h: outputs for the wallet of the published
// 25-word test seed (kINKFixtureSeed in the tests) as a hot wallet exports them,
// and transactions that spend them.
//
// The outputs exist on no chain. Their keys are worked out here from that seed,
// and so are their key images, without wallet2's table of subaddresses, so that
// the tests can compare. No secret is involved.
//
// check-change-address.cpp uses the functions here too.
//
// Needs the build tree that build-monero-c-sim.sh leaves in the submodule; it is
// compiled, linked and run as the head of make-unsigned-tx-fixtures.cpp says.
// Each run gives different codes.
#include "wallet/wallet2.h"
#include "mnemonics/electrum-words.h"
#include "bc-ur/src/bc-ur.hpp"
#include <cstdio>

using namespace cryptonote;
using tools::wallet2;
typedef subaddress_index Index;

static const char *SEED = "washing thirsty occur lectures tuesday fainted toxic adapt "
    "abnormal memoir nylon mostly building shrugged online ember northern "
    "ruby woes dauntless boil family illness inroads northern";

static const uint64_t XMR = 1000000000000ull;

static account_keys keys;       // of the signer
static std::unique_ptr<wallet2> hot; // view-only, as in the user's other wallet

struct Output {
    Index index;
    wallet2::exported_transfer_details exported;
    crypto::key_image image;
};

// An invented payment to the wallet's subaddress `index`, output number `position`
// of its transaction.
static Output receive(Index index, uint64_t amount, uint64_t position = 0) {
    static uint64_t global = 1000;
    hw::device &device = hw::get_device("default");
    const account_public_address to = device.get_subaddress(keys, index);
    keypair tx = keypair::generate(device);
    crypto::public_key tx_pub = index.is_zero() ? tx.pub
        : rct::rct2pk(rct::scalarmultKey(rct::pk2rct(to.m_spend_public_key), rct::sk2rct(tx.sec)));
    crypto::key_derivation derivation;
    crypto::public_key onetime, check;
    crypto::secret_key secret;
    crypto::generate_key_derivation(to.m_view_public_key, tx.sec, derivation);
    crypto::derive_public_key(derivation, position, to.m_spend_public_key, onetime);
    crypto::derive_secret_key(derivation, position, keys.m_spend_secret_key, secret);
    if (!index.is_zero()) {
        const crypto::secret_key more = device.get_subaddress_secret_key(keys.m_view_secret_key, index);
        sc_add((unsigned char *)&secret, (unsigned char *)&secret, (const unsigned char *)&more);
    }
    if (!crypto::secret_key_to_public_key(secret, check) || check != onetime) exit(2);

    Output output{index, {}, {}};
    crypto::generate_key_image(onetime, secret, output.image);
    wallet2::exported_transfer_details &e = output.exported;
    e.m_pubkey = onetime;
    e.m_internal_output_index = position;
    e.m_global_output_index = global += 100;
    e.m_tx_pubkey = tx_pub;
    e.m_flags.m_rct = 1;
    e.m_amount = amount;
    e.m_subaddr_index_major = index.major;
    e.m_subaddr_index_minor = index.minor;
    return output;
}

// The same output, as exported once the hot wallet has its key image, or says so.
static Output known(Output output) {
    output.exported.m_flags.m_key_image_known = 1;
    return output;
}
static std::vector<Output> known(std::vector<Output> outputs) {
    for (Output &output : outputs) output = known(output);
    return outputs;
}
static Output spent(Output output) {
    output.exported.m_flags.m_spent = 1;
    return output;
}

static std::string encode(const char *type, const std::string &blob) {
    ur::ByteVector cbor;
    ur::CborLite::encodeBytes(cbor, ur::string_to_bytes(blob));
    return ur::UREncoder(ur::UR(type, cbor), 1 << 20).next_part();
}

static void print(const char *comment, const char *name, const std::string &text) {
    printf("\n/// %s\nstatic NSString *const %s =", comment, name);
    for (size_t i = 0; i < text.size(); i += 88) printf("\n    @\"%s\"", text.substr(i, 88).c_str());
    printf(";\n");
}

// `body` as the contents of an outputs code: encrypted and signed with the view key.
static std::string outputs_body_ur(const std::string &body) {
    std::string header((const char *)&keys.m_account_address.m_spend_public_key, 32);
    header += std::string((const char *)&keys.m_account_address.m_view_public_key, 32);
    return encode("xmr-output", "Monero output export\004" + hot->encrypt_with_view_secret_key(header + body));
}

// The outputs from number `offset` on, up to the last one.
template<typename Details>
static std::string outputs_ur(const std::vector<Details> &details, uint64_t offset = 0) {
    auto all = std::make_tuple(offset, offset + uint64_t(details.size()), details);
    std::ostringstream oss;
    binary_archive<true> ar(oss);
    if (!::serialization::serialize(ar, all)) exit(3);
    return outputs_body_ur(oss.str());
}

static std::vector<wallet2::exported_transfer_details> exported(const std::vector<Output> &outputs) {
    std::vector<wallet2::exported_transfer_details> all;
    for (const Output &output : outputs) all.push_back(output.exported);
    return all;
}

static std::string outputs_ur(const std::vector<Output> &outputs) { return outputs_ur(exported(outputs)); }

// As a hot wallet from before the short format exports them.
static std::string old_outputs_ur(const std::vector<Output> &outputs) {
    std::vector<wallet2::transfer_details> all;
    for (const Output &output : outputs) {
        const wallet2::exported_transfer_details &e = output.exported;
        wallet2::transfer_details d{};
        tx_out out;
        out.amount = e.m_amount;
        out.target = txout_to_key(e.m_pubkey);
        d.m_tx.vout.push_back(out);
        d.m_tx.version = 2;
        add_tx_pub_key_to_extra(d.m_tx, e.m_tx_pubkey);
        d.m_global_output_index = e.m_global_output_index;
        d.m_mask = rct::identity();
        d.m_amount = e.m_amount;
        d.m_rct = true;
        d.m_key_image_known = e.m_flags.m_key_image_known;
        d.m_subaddr_index = output.index;
        all.push_back(d);
    }
    return outputs_ur(all);
}

// Spends `in`, output number `number` of the wallet, and pays 0.5 XMR to somebody
// else. The change goes to the wallet's own address `change`. It carries `carried`.
static wallet2::unsigned_tx_set tx_set(const Output &in, size_t number, Index change, const std::vector<Output> &carried) {
    const wallet2::exported_transfer_details &e = in.exported;
    wallet2::tx_construction_data c{};
    tx_source_entry source{};
    for (uint64_t i = 0; i < 16; i++) {
        rct::ctkey member{rct::pkGen(), rct::pkGen()};
        if (i == 3) member = rct::ctkey{rct::pk2rct(e.m_pubkey), rct::commit(e.m_amount, rct::identity())};
        source.outputs.push_back({e.m_global_output_index - 3 + i, member});
    }
    source.real_output = 3;
    source.real_out_tx_key = e.m_tx_pubkey;
    source.real_output_in_tx_index = 0;
    source.amount = e.m_amount;
    source.rct = true;
    source.mask = rct::identity();
    c.sources.push_back(source);
    c.selected_transfers.push_back(number);

    account_base payee;
    payee.generate();
    tx_destination_entry to(XMR / 2, payee.get_keys().m_account_address, false);
    to.original = get_account_address_as_str(MAINNET, false, to.addr);
    c.change_dts = tx_destination_entry(e.m_amount - XMR / 2 - XMR / 10,
        hw::get_device("default").get_subaddress(keys, change), !change.is_zero());
    c.dests = {to};
    c.splitted_dsts = {to, c.change_dts};
    c.use_rct = true;
    c.use_view_tags = true;
    c.construction_flags = 3;
    c.rct_config = {rct::RangeProofPaddedBulletproof, 4};
    c.subaddr_account = change.major;
    c.subaddr_indices.insert(in.index.minor);

    wallet2::unsigned_tx_set set;
    set.txes = {c};
    set.new_transfers = std::make_tuple(uint64_t(carried.empty() ? number + 1 : 0),
        uint64_t(carried.empty() ? number + 1 : carried.size()), exported(carried));
    return set;
}

static std::string tx_ur(const Output &in, size_t number, Index change, const std::vector<Output> &carried) {
    wallet2::unsigned_tx_set set = tx_set(in, number, change, carried);
    std::ostringstream oss;
    binary_archive<true> ar(oss);
    if (!::serialization::serialize(ar, set)) exit(4);
    return encode("xmr-txunsigned", "Monero unsigned tx set\005" + hot->encrypt_with_view_secret_key(oss.str()));
}

// Sets `keys` and `hot`, and returns the secret spend key.
static crypto::secret_key make_wallets() {
    crypto::secret_key spend;
    std::string language;
    if (!crypto::ElectrumWords::words_to_bytes(SEED, spend, language)) exit(1);
    account_base account;
    account.generate(spend, true, false);
    keys = account.get_keys();
    hot.reset(new wallet2(MAINNET, 1, true));
    hot->generate("", "", keys.m_account_address, keys.m_view_secret_key, false);
    return spend;
}

// check-change-address.cpp includes this file and has a main() of its own.
#ifndef INK_NO_MAIN
int main() {
    make_wallets();

    printf("// INKOutputFixtures.h — outputs for the wallet of the published 25-word test\n"
           "// seed, and transactions that spend them. Printed by\n"
           "// Scripts/make-output-fixtures.cpp. They exist on no chain, so they are worth\n"
           "// nothing.\n"
           "//\n"
           "// (3,7) is subaddress 7 of account 3. With its table of 50 x 200 subaddresses a\n"
           "// wallet that has received nothing yet knows (0,200) but not (0,201), and\n"
           "// (50,0) but not (51,0). The table grows with what the wallet receives.\n"
           "#import <Foundation/Foundation.h>\n");

    const Output main_ = receive({0, 0}, 1 * XMR), other = receive({3, 7}, 2 * XMR), high = receive({0, 150}, 3 * XMR),
        bad = receive({0, 201}, 4 * XMR), beyond = receive({0, 351}, 5 * XMR);
    const std::vector<Output> good = {main_, other, high};

    printf("\n/// The key images of kINKGoodOutputsUR's outputs, worked out without a table.\n"
           "static NSString *const kINKGoodKeyImages[] = {");
    for (const Output &output : good) printf("\n    @\"%s\",", epee::string_tools::pod_to_hex(output.image).c_str());
    printf("\n};\n");
    print("1 XMR on (0,0), 2 XMR on (3,7) and 3 XMR on (0,150).", "kINKGoodOutputsUR", outputs_ur(good));
    print("The same in the format of older hot wallets.", "kINKGoodOutputsOldFormatUR", old_outputs_ur(good));

    // Each holds the outputs on (0,0) and (3,7), and one on (0,201), which the
    // wallet must refuse, wherever it stands.
    const std::vector<Output> first = {bad, main_, other}, middle = {main_, bad, other}, last = {main_, other, bad};
    print("(0,201), (0,0), (3,7).", "kINKBadFirstUR", outputs_ur(first));
    print("(0,0), (0,201), (3,7).", "kINKBadMiddleUR", outputs_ur(middle));
    print("(0,0), (3,7), (0,201).", "kINKBadLastUR", outputs_ur(last));
    print("The same three from a hot wallet that says it has the key images.", "kINKBadFirstKnownUR", outputs_ur(known(first)));
    print("See above.", "kINKBadMiddleKnownUR", outputs_ur(known(middle)));
    print("See above.", "kINKBadLastKnownUR", outputs_ur(known(last)));
    print("(0,0), (3,7), (0,201) in the format of older hot wallets.", "kINKBadLastOldFormatUR", old_outputs_ur(last));
    print("See above; the hot wallet says it has the key images.", "kINKBadLastKnownOldFormatUR", old_outputs_ur(known(last)));
    print("As kINKBadLastKnownUR, and says that the output on (0,0) is spent.", "kINKSpentAndBadLastUR",
        outputs_ur({known(spent(main_)), known(other), known(bad)}));

    // For a wallet that has imported kINKGoodOutputsUR. It has received on (0,150),
    // so it knows (0,350) but not (0,351).
    print("(0,351) in place of (0,0), then (3,7) and (0,150).", "kINKLaterBadFirstUR", outputs_ur({known(beyond), known(other), known(high)}));
    print("(0,0), (0,351) in place of (3,7), then (0,150).", "kINKLaterBadMiddleUR", outputs_ur({main_, beyond, high}));
    print("(0,0), said to be spent, (3,7), and (0,351) in place of (0,150).", "kINKLaterBadLastUR",
        outputs_ur({known(spent(main_)), known(other), known(beyond)}));
    print("All three, and (0,351) after them.", "kINKLaterBadAddedUR", outputs_ur({known(main_), known(other), known(high), beyond}));
    print("The same from a hot wallet that says it has the fourth key image too.", "kINKLaterBadAddedKnownUR",
        outputs_ur(known({main_, other, high, beyond})));
    print("The same in the format of older hot wallets.", "kINKLaterBadAddedOldFormatUR", old_outputs_ur(known({main_, other, high, beyond})));
    print("(0,351) alone: fewer outputs than the wallet has.", "kINKLaterBadAloneUR", outputs_ur({known(beyond)}));
    print("All three, and (0,350) after them, which it must accept.", "kINKLaterGoodAddedUR", outputs_ur({known(main_), known(other), known(high), receive({0, 350}, XMR)}));

    // The edges of the table, one output each.
    print("One output on (0,200).", "kINKOutput0_200UR", outputs_ur({receive({0, 200}, XMR)}));
    print("One output on (0,201).", "kINKOutput0_201UR", outputs_ur({bad}));
    print("One output on (3,7).", "kINKOutput3_7UR", outputs_ur({other}));
    print("One output on (3,200).", "kINKOutput3_200UR", outputs_ur({receive({3, 200}, XMR)}));
    print("One output on (3,201), in an account that has received nothing yet.", "kINKOutput3_201UR",
        outputs_ur({receive({3, 201}, XMR)}));
    print("One output on (50,0).", "kINKOutput50_0UR", outputs_ur({receive({50, 0}, XMR)}));
    print("One output on (51,0).", "kINKOutput51_0UR", outputs_ur({receive({51, 0}, XMR)}));

    // How far one import may enlarge the table: by 40,000 subaddresses. An output on
    // (50,0) adds the 50 accounts after it, with 200 each, and so do the next ones.
    std::vector<Output> accounts;
    for (uint32_t account = 50; account <= 200; account += 50) accounts.push_back(receive({account, 0}, XMR));
    std::vector<Output> enough = accounts, too_many = accounts;
    enough.push_back(main_);
    too_many.push_back(receive({0, 1}, XMR));
    print("(50,0), (100,0), (150,0), (200,0), (0,0): 40,000 more subaddresses.", "kINK40000SubaddressesUR", outputs_ur(enough));
    print("The same in the format of older hot wallets.", "kINK40000SubaddressesOldFormatUR", old_outputs_ur(enough));
    print("The same with (0,1) in place of (0,0): one more.", "kINK40001SubaddressesUR", outputs_ur(too_many));
    print("The same in the format of older hot wallets.", "kINK40001SubaddressesOldFormatUR", old_outputs_ur(too_many));
    std::vector<Output> used;
    for (uint32_t account = 0; account < 50; account++) used.push_back(receive({account, 199}, XMR));
    print("One output on the last of the 200 subaddresses of each of the 50 accounts.", "kINKEveryAccountUsedUR", outputs_ur(used));

    // How many outputs before the wallet's own, in their transactions, one import
    // may stand for: 1,000,000.
    std::vector<Output> behind_enough, behind_too_many;
    for (int i = 0; i < 15; i++) behind_enough.push_back(receive({0, 0}, XMR, 65535));
    behind_too_many = behind_enough;
    behind_enough.push_back(receive({0, 0}, XMR, 1000000 - 15 * 65535));
    behind_too_many.push_back(receive({0, 0}, XMR, 1000001 - 15 * 65535));
    print("16 outputs on (0,0), after 1,000,000 others in their transactions.", "kINK1000000PlaceholdersUR", outputs_ur(behind_enough));
    print("The same after 1,000,001.", "kINK1000001PlaceholdersUR", outputs_ur(behind_too_many));

    // Contents.
    print("No outputs, as a wallet exports them that has received nothing.", "kINKNoOutputsUR", outputs_ur(std::vector<Output>()));
    print("No outputs either, but because the hot wallet has the key images of all three: what it exports as new.",
        "kINKNothingNewUR", outputs_ur(std::vector<wallet2::exported_transfer_details>(), 3));
    {
        // As a later version could write them: with something more at the end.
        auto all = std::make_tuple(uint64_t(0), uint64_t(1), exported({main_}));
        std::ostringstream oss;
        binary_archive<true> ar(oss);
        if (!::serialization::serialize(ar, all)) return 3;
        print("One output on (0,0), in a format that this version does not know.", "kINKUnknownFormatUR", outputs_body_ur(oss.str() + "more"));
    }

    // Transactions. Each pays 0.5 XMR to somebody else for a fee of 0.1 XMR.
    print("Spends the output on (0,0), and carries kINKBadLastUR's outputs.", "kINKTxWithBadOutputsUR",
        tx_ur(main_, 0, {0, 0}, last));
    print("The same, with kINKBadLastKnownUR's outputs.", "kINKTxWithKnownBadOutputsUR",
        tx_ur(main_, 0, {0, 0}, known(last)));
    print("Spends the output on (0,150), and carries it.", "kINKTxFrom0_150UR", tx_ur(high, 0, {0, 0}, {high}));
    print("Spends the output on (3,7), with the change to (3,0). It carries no output: only a wallet that has\n"
          "/// imported kINKGoodOutputsUR can sign it.", "kINKTxFrom3_7UR", tx_ur(other, 1, {3, 0}, {}));
    print("Spends an output on (0,300) that no code here holds, as number 3. A wallet that has imported\n"
          "/// kINKGoodOutputsUR has that subaddress in its table, and finds only the output missing.", "kINKTxFrom0_300UR",
        tx_ur(receive({0, 300}, XMR), 3, {0, 0}, {}));
    print("Spends the output on (0,0), and carries it. The change goes to (0,7), which a wallet knows only from its\n"
          "/// table.", "kINKTxWithChangeTo0_7UR", tx_ur(main_, 0, {0, 7}, {main_}));
    print("The same with the change to (1,0), the main address of an account.", "kINKTxWithChangeTo1_0UR", tx_ur(main_, 0, {1, 0}, {main_}));
    print("The last account that a wallet knows from the start.", "kINKTxWithChangeTo49_0UR", tx_ur(main_, 0, {49, 0}, {main_}));
    print("One that a wallet knows only once it has received something on (1,0) or above.", "kINKTxWithChangeTo50_0UR",
        tx_ur(main_, 0, {50, 0}, {main_}));
    std::vector<Output> carried = too_many;
    carried.insert(carried.begin(), main_);
    print("Spends the output on (0,0), and carries kINK40001SubaddressesUR's outputs too.", "kINKTxWith40001SubaddressesUR",
        tx_ur(main_, 0, {0, 0}, carried));
    return 0;
}
#endif
