//! Against a real xrpld in standalone mode, with Mainnet's amendments: a treasury with a weighted
//! signer list, tickets and its master key disabled, and payments proposed, signed offline by its
//! signers, combined and sent, each checked against what the ledger does.
//!
//!   docker run -d --rm -p 127.0.0.1:5005:5005 -v "$PWD/testdata/xrpld-standalone.cfg:/etc/xrpld/standalone.cfg:ro" \
//!     rippleci/xrpld@sha256:e77ed5a956a32842929d0a2f2c581cab88e2e72e1d9af7df7330938231364d03 --standalone --start --conf /etc/xrpld/standalone.cfg
//!   XRPLD_URL=http://127.0.0.1:5005 cargo test --test ledger -- --test-threads 1
//!
//! One thread, as every test funds its accounts from the one genesis account. Without XRPLD_URL,
//! the tests pass without doing anything.

use std::time::Duration;

use serde_json::{Value, json};
use treasury::Error;
use treasury::address::account_id;
use treasury::ledger::{Ledger, Wallet, tx_hash};
use treasury::proposal::{self, Proposal, Signature, fee_for};
use treasury::signers::{Signer, SignerList};
use treasury::tickets::reserve;

/// The genesis account of a standalone ledger, with the seed the XRP Ledger's documentation gives
/// for it. It exists only on standalone servers.
const GENESIS_SEED: &str = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb";

fn ledger() -> Option<Ledger> {
    let url = std::env::var("XRPLD_URL").ok().filter(|u| !u.is_empty())?;
    Some(Ledger::new(&url, true).with_polling(Duration::from_millis(100), Duration::from_secs(60)))
}

fn rand_bytes() -> [u8; 16] {
    // The standard library's hasher is randomly keyed per process, which is enough for a test seed.
    use std::hash::{BuildHasher, RandomState};
    let a = RandomState::new().hash_one(1u8).to_le_bytes();
    let b = RandomState::new().hash_one(2u8).to_le_bytes();
    let mut out = [0u8; 16];
    out[..8].copy_from_slice(&a);
    out[8..].copy_from_slice(&b);
    out
}

/// A new account, funded from the genesis account, with a secp256k1 seed from xrpld's
/// wallet_propose or an Ed25519 one made here.
fn funded(l: &Ledger, drops: u64, ed25519: bool) -> (Wallet, String) {
    let seed = if ed25519 {
        xrpl::core::keypairs::generate_seed(
            Some(rand_bytes()),
            Some(xrpl::constants::CryptoAlgorithm::ED25519),
        )
        .unwrap()
    } else {
        l.call("wallet_propose", json!({})).unwrap()["master_seed"]
            .as_str()
            .unwrap()
            .to_string()
    };
    let w = Wallet::from_seed(&seed).unwrap();
    let genesis = Wallet::from_seed(GENESIS_SEED).unwrap();
    l.submit(&genesis, json!({ "TransactionType": "Payment", "Destination": w.address, "Amount": drops.to_string() }))
        .unwrap();
    (w, seed)
}

fn balance(l: &Ledger, address: &str) -> u64 {
    l.call(
        "account_info",
        json!({ "account": address, "ledger_index": "validated" }),
    )
    .unwrap()["account_data"]["Balance"]
        .as_str()
        .unwrap()
        .parse()
        .unwrap()
}

/// Why the server or the ledger refused a transaction: the ledger's code, or the server's error,
/// as it checks a transaction's signatures before it sends it on.
fn refused<T: std::fmt::Debug>(result: Result<T, Error>) -> String {
    match result {
        Err(Error::Refused { code, .. }) => code,
        Err(Error::Rpc { code, message, .. }) => format!("{code}: {message}"),
        other => panic!("expected the ledger to refuse it, got {other:?}"),
    }
}

/// A treasury with four signers weighing 3, 2, 2 and 1, a quorum of 5, five tickets and its master
/// key disabled. Two signers have Ed25519 keys, and two secp256k1.
struct Treasury {
    l: Ledger,
    wallet: Wallet,
    address: String,
    list: SignerList,
    /// Each signer's seed, in the list's order.
    seeds: Vec<String>,
    destination: String,
}

impl Treasury {
    fn new(l: Ledger) -> Treasury {
        let (wallet, _) = funded(&l, 1_000_000_000, false);
        let mut seeds = Vec::new();
        let mut signers = Vec::new();
        for (i, weight) in [3u16, 2, 2, 1].into_iter().enumerate() {
            let (w, seed) = funded(&l, 20_000_000, i % 2 == 1);
            signers.push(Signer {
                account: w.address,
                weight,
            });
            seeds.push(seed);
        }
        let list = SignerList { signers, quorum: 5 };
        l.submit(&wallet, list.set_tx(&wallet.address).unwrap())
            .unwrap();
        l.submit(
            &wallet,
            json!({ "TransactionType": "TicketCreate", "TicketCount": 5 }),
        )
        .unwrap();
        l.submit(
            &wallet,
            json!({ "TransactionType": "AccountSet", "SetFlag": 4 }),
        )
        .unwrap();
        let (dest, _) = funded(&l, 20_000_000, false);
        let address = wallet.address.clone();
        Treasury {
            l,
            wallet,
            address,
            list,
            seeds,
            destination: dest.address,
        }
    }

    fn tickets(&self) -> Vec<u32> {
        self.l.treasury(&self.address).unwrap().tickets
    }

    fn pay(&self, drops: u64, ticket: u32) -> Proposal {
        let fee = fee_for(self.l.base_fee().unwrap(), self.list.signers.len());
        Proposal::payment(&self.address, &self.destination, drops, None, ticket, fee).unwrap()
    }

    /// Signatures of the proposal from the signers at these places on the list.
    fn sign(&self, p: &Proposal, who: &[usize]) -> Vec<Signature> {
        who.iter()
            .map(|i| proposal::sign(p, &self.seeds[*i]).unwrap())
            .collect()
    }
}

macro_rules! need_ledger {
    () => {
        match ledger() {
            Some(l) => l,
            None => return,
        }
    };
}

#[test]
fn the_treasury_is_set_up_as_asked() {
    let t = Treasury::new(need_ledger!());
    let read = t.l.treasury(&t.address).unwrap();
    // The ledger keeps the signers in the order of their account IDs.
    let mut want = t.list.signers.clone();
    want.sort_by_key(|s| account_id(&s.account).unwrap());
    let got = read.signers.unwrap();
    assert_eq!((got.signers, got.quorum), (want, 5));
    assert!(read.master_disabled);
    assert_eq!(read.tickets.len(), 5);
    // With its master key disabled, the treasury can't sign alone.
    let pay =
        json!({ "TransactionType": "Payment", "Destination": t.destination, "Amount": "1000000" });
    assert_eq!(refused(t.l.submit(&t.wallet, pay)), "tefMASTER_DISABLED");
}

#[test]
fn signatures_from_a_quorum_are_accepted_by_xrpld() {
    let t = Treasury::new(need_ledger!());
    let before = balance(&t.l, &t.destination);
    let p = t.pay(3_000_000, t.tickets()[0]);
    // 3 + 2: exactly the quorum.
    let sigs = t.sign(&p, &[0, 1]);
    let (blob, hash) = proposal::combine(&p, &sigs, &t.list).unwrap();
    let outcome = t.l.send(&blob, &hash, None).unwrap();
    assert_eq!(outcome.code, "tesSUCCESS");
    assert_eq!(balance(&t.l, &t.destination), before + 3_000_000);
    // Every signer at once, keys of both types, is more than enough.
    let p = t.pay(1_000_000, t.tickets()[0]);
    let (blob, hash) = proposal::combine(&p, &t.sign(&p, &[0, 1, 2, 3]), &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
    assert_eq!(balance(&t.l, &t.destination), before + 4_000_000);
}

#[test]
fn one_weight_short_of_the_quorum_is_refused_before_sending() {
    let t = Treasury::new(need_ledger!());
    let p = t.pay(1_000_000, t.tickets()[0]);
    // 2 + 2: one short of 5.
    let sigs = t.sign(&p, &[1, 2]);
    let err = proposal::combine(&p, &sigs, &t.list)
        .unwrap_err()
        .to_string();
    assert!(err.contains("weigh 4, short of the quorum of 5"), "{err}");
    // The ledger agrees, if they're sent anyway.
    let (blob, hash) = proposal::assemble(&p, &sigs).unwrap();
    assert_eq!(refused(t.l.send(&blob, &hash, None)), "tefBAD_QUORUM");
    // Adding the lightest signer reaches it.
    let (blob, hash) = proposal::combine(&p, &t.sign(&p, &[1, 2, 3]), &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
}

#[test]
fn signers_are_put_in_the_order_the_ledger_requires() {
    let t = Treasury::new(need_ledger!());
    let p = t.pay(1_000_000, t.tickets()[0]);
    let mut sigs = t.sign(&p, &[0, 1, 2, 3]);
    // Out of order, by account ID.
    sigs.sort_by_key(|s| std::cmp::Reverse(account_id(&s.account).unwrap()));
    // Put in that order by hand, xrpld refuses to send them.
    let mut tx = p.tx().clone();
    tx["Signers"] = Value::Array(
        sigs.iter()
            .map(|s| json!({ "Signer": { "Account": s.account, "SigningPubKey": s.public_key, "TxnSignature": s.signature } }))
            .collect(),
    );
    let blob = xrpl::core::binarycodec::encode(&tx).unwrap();
    let hash = tx_hash(&blob).unwrap();
    let code = refused(t.l.send(&blob, &hash, None));
    assert!(code.contains("Unsorted Signers array"), "{code}");
    // combine puts them in order, and the ledger accepts them.
    let (blob, hash) = proposal::combine(&p, &sigs, &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
}

#[test]
fn a_changed_proposal_invalidates_its_signatures() {
    let t = Treasury::new(need_ledger!());
    let ticket = t.tickets()[0];
    let p = t.pay(1_000_000, ticket);
    let sigs = t.sign(&p, &[0, 1]);
    // The same payment, for more.
    let changed = t.pay(9_000_000, ticket);
    let err = proposal::combine(&changed, &sigs, &t.list)
        .unwrap_err()
        .to_string();
    assert!(err.contains("has changed since"), "{err}");
    // xrpld refuses to send them, if they're sent anyway.
    let (blob, hash) = proposal::assemble(&changed, &sigs).unwrap();
    let code = refused(t.l.send(&blob, &hash, None));
    assert!(code.contains("Invalid signature on account"), "{code}");
}

#[test]
fn payments_succeed_out_of_order_with_tickets() {
    let t = Treasury::new(need_ledger!());
    let before = balance(&t.l, &t.destination);
    let tickets = t.tickets();
    let ps: Vec<Proposal> = tickets[..3]
        .iter()
        .enumerate()
        .map(|(i, k)| t.pay(1_000_000 * (i as u64 + 1), *k))
        .collect();
    let signed: Vec<(String, String)> = ps
        .iter()
        .map(|p| proposal::combine(p, &t.sign(p, &[0, 2]), &t.list).unwrap())
        .collect();
    // The last ticket first, then the first, then the middle one.
    for i in [2, 0, 1] {
        let (blob, hash) = &signed[i];
        t.l.send(blob, hash, None).unwrap();
    }
    assert_eq!(balance(&t.l, &t.destination), before + 6_000_000);
    assert_eq!(t.tickets(), tickets[3..].to_vec());
}

#[test]
fn a_ticket_is_never_used_twice() {
    let t = Treasury::new(need_ledger!());
    let tickets = t.tickets();
    // reserve never hands out a ticket another proposal has.
    assert_eq!(reserve(&tickets, &[tickets[0]]).unwrap(), tickets[1]);
    let first = t.pay(1_000_000, tickets[0]);
    let second = t.pay(2_000_000, tickets[0]);
    let (blob, hash) = proposal::combine(&first, &t.sign(&first, &[0, 1]), &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
    assert!(!t.tickets().contains(&tickets[0]));
    let (blob, hash) = proposal::combine(&second, &t.sign(&second, &[0, 1]), &t.list).unwrap();
    assert_eq!(refused(t.l.send(&blob, &hash, None)), "tefNO_TICKET");
}

#[test]
fn an_unreachable_quorum_is_refused() {
    let l = need_ledger!();
    let (owner, _) = funded(&l, 100_000_000, false);
    let (a, _) = funded(&l, 20_000_000, false);
    let list = SignerList {
        signers: vec![Signer {
            account: a.address.clone(),
            weight: 2,
        }],
        quorum: 3,
    };
    let err = list.check(&owner.address).unwrap_err().to_string();
    assert!(err.contains("can't be reached"), "{err}");
    // The ledger agrees.
    let tx = json!({ "TransactionType": "SignerListSet", "SignerQuorum": 3,
        "SignerEntries": [{ "SignerEntry": { "Account": a.address, "SignerWeight": 2 } }] });
    assert_eq!(refused(l.submit(&owner, tx)), "temBAD_QUORUM");
}

#[test]
fn each_list_the_ledger_refuses_is_refused_first() {
    let l = need_ledger!();
    let (owner, _) = funded(&l, 100_000_000, false);
    let (a, _) = funded(&l, 20_000_000, false);
    let (b, _) = funded(&l, 20_000_000, false);
    let entry = |account: &str, weight: u16| Signer {
        account: account.to_string(),
        weight,
    };
    let cases = [
        (
            "a weight of 0",
            vec![entry(&a.address, 0), entry(&b.address, 1)],
            1,
            "temBAD_WEIGHT",
        ),
        (
            "the owner",
            vec![entry(&owner.address, 1), entry(&a.address, 1)],
            1,
            "temBAD_SIGNER",
        ),
        (
            "a signer twice",
            vec![entry(&a.address, 1), entry(&a.address, 1)],
            1,
            "temBAD_SIGNER",
        ),
        (
            "a quorum of 0",
            vec![entry(&a.address, 1), entry(&b.address, 1)],
            0,
            "temMALFORMED",
        ),
    ];
    for (what, signers, quorum, code) in cases {
        let list = SignerList { signers, quorum };
        assert!(
            list.check(&owner.address).is_err(),
            "{what} is refused here"
        );
        // Sent anyway, as the ledger would get it.
        let entries: Vec<_> = list
            .signers
            .iter()
            .map(|s| json!({ "SignerEntry": { "Account": s.account, "SignerWeight": s.weight } }))
            .collect();
        let tx = json!({ "TransactionType": "SignerListSet", "SignerQuorum": quorum, "SignerEntries": entries });
        assert_eq!(refused(l.submit(&owner, tx)), code, "{what}");
    }
}

#[test]
fn the_fee_covers_every_signer_and_less_is_refused() {
    let t = Treasury::new(need_ledger!());
    let base = t.l.base_fee().unwrap();
    let ticket = t.tickets()[0];
    let p = t.pay(1_000_000, ticket);
    assert_eq!(p.fee(), base * 5);
    // A fee for one signature, with two signing, is too little.
    let cheap =
        Proposal::payment(&t.address, &t.destination, 1_000_000, None, ticket, base).unwrap();
    let (blob, hash) = proposal::combine(&cheap, &t.sign(&cheap, &[0, 1]), &t.list).unwrap();
    assert_eq!(refused(t.l.send(&blob, &hash, None)), "telINSUF_FEE_P");
    let (blob, hash) = proposal::combine(&p, &t.sign(&p, &[0, 1]), &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
}

#[test]
fn more_tickets_are_made_by_the_signers() {
    let t = Treasury::new(need_ledger!());
    let fee = fee_for(t.l.base_fee().unwrap(), t.list.signers.len());
    let p = Proposal::tickets(&t.address, 10, t.tickets()[0], fee).unwrap();
    let (blob, hash) = proposal::combine(&p, &t.sign(&p, &[0, 3, 2]), &t.list).unwrap();
    t.l.send(&blob, &hash, None).unwrap();
    // One used, ten made.
    assert_eq!(t.tickets().len(), 14);
}
