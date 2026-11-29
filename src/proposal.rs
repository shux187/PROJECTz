//! A transaction waiting for signatures: a payment from the treasury, or more tickets for it.
//!
//! Each signer signs it on their own machine, with no network, as xrpld's multi-signing defines:
//! the transaction with an empty `SigningPubKey`, prefixed `SMT\0` and followed by the signer's
//! account ID. Once the signatures' weight meets the quorum, they're put in the `Signers` field in
//! the order the ledger requires, by account ID, and the transaction can be sent by anyone.
//!
//! A proposal is identified by the hash of everything signed. Each signature records the
//! proposal it signed, so a proposal changed after anyone signed it is refused, with who signed
//! what, before the ledger would refuse it.

use std::borrow::Cow;
use std::collections::BTreeSet;

use serde_json::{Map, Value, json};
use sha2::{Digest, Sha512};
use xrpl::core::binarycodec::{encode, encode_for_multisigning, encode_for_signing};
use xrpl::core::keypairs::derive_classic_address;

use crate::address::account_id;
use crate::ledger::tx_hash;
use crate::signers::SignerList;
use crate::tickets::check_count;
use crate::{Error, Result, keys};

/// All the XRP there is, in drops.
const MAX_DROPS: u64 = 100_000_000_000 * 1_000_000;

/// The most a proposal pays as its fee, in drops: 1 XRP, so a mistaken or hostile fee can't empty
/// the treasury.
pub const MAX_FEE: u64 = 1_000_000;

/// The fields a proposal may have. Anything else is refused, so a signer sees everything they sign.
const FIELDS: [&str; 10] = [
    "TransactionType",
    "Account",
    "Sequence",
    "TicketSequence",
    "Fee",
    "SigningPubKey",
    "Destination",
    "Amount",
    "DestinationTag",
    "TicketCount",
];

/// What a multi-signed transaction's fee must be at least: the base fee for each signer, and one
/// more.
pub fn fee_for(base: u64, signers: usize) -> u64 {
    let signers = u64::try_from(signers).unwrap_or(u64::MAX);
    base.saturating_mul(signers.saturating_add(1))
}

/// A transaction waiting for signatures.
#[derive(Debug, Clone, PartialEq)]
pub struct Proposal {
    tx: Value,
}

/// One signer's signature of a proposal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Signature {
    pub account: String,
    pub public_key: String,
    pub signature: String,
    /// The ID of the proposal signed.
    pub proposal: String,
}

fn field_u64(tx: &Value, name: &str) -> Option<u64> {
    tx.get(name).and_then(Value::as_u64)
}

fn drops(text: &str) -> Option<u64> {
    let d: u64 = text.parse().ok()?;
    (d.to_string() == text).then_some(d)
}

impl Proposal {
    /// A payment of `amount` drops from the treasury to `destination`, with ticket `ticket`, paying
    /// `fee` drops.
    pub fn payment(
        treasury: &str,
        destination: &str,
        amount: u64,
        destination_tag: Option<u32>,
        ticket: u32,
        fee: u64,
    ) -> Result<Proposal> {
        let mut tx = json!({
            "TransactionType": "Payment",
            "Account": treasury,
            "Destination": destination,
            "Amount": amount.to_string(),
            "Sequence": 0,
            "TicketSequence": ticket,
            "Fee": fee.to_string(),
            "SigningPubKey": "",
        });
        if let Some(tag) = destination_tag {
            tx["DestinationTag"] = json!(tag);
        }
        Proposal::from_tx(tx)
    }

    /// A TicketCreate of `count` more tickets for the treasury, itself with ticket `ticket`.
    pub fn tickets(treasury: &str, count: u32, ticket: u32, fee: u64) -> Result<Proposal> {
        Proposal::from_tx(json!({
            "TransactionType": "TicketCreate",
            "Account": treasury,
            "TicketCount": count,
            "Sequence": 0,
            "TicketSequence": ticket,
            "Fee": fee.to_string(),
            "SigningPubKey": "",
        }))
    }

    /// A proposal from its transaction, checked: a payment of XRP or a TicketCreate, from a valid
    /// account, with a ticket, a fee of at most 1 XRP, an empty signing key, and nothing else.
    pub fn from_tx(tx: Value) -> Result<Proposal> {
        let bad = |why: &str| Error::Invalid(format!("the proposal {why}"));
        let obj = tx.as_object().ok_or_else(|| bad("isn't a transaction"))?;
        if let Some(extra) = obj.keys().find(|k| !FIELDS.contains(&k.as_str())) {
            return Err(bad(&format!("has a field it shouldn't, {extra:.40?}")));
        }
        account_id(
            tx["Account"]
                .as_str()
                .ok_or_else(|| bad("has no account"))?,
        )?;
        if field_u64(&tx, "Sequence") != Some(0) {
            return Err(bad("must have a Sequence of 0, as it uses a ticket"));
        }
        match field_u64(&tx, "TicketSequence") {
            Some(t) if t > 0 && u32::try_from(t).is_ok() => {}
            _ => return Err(bad("has no ticket")),
        }
        let fee = tx["Fee"]
            .as_str()
            .and_then(drops)
            .ok_or_else(|| bad("has no fee in drops"))?;
        if fee == 0 || fee > MAX_FEE {
            return Err(bad(&format!(
                "pays a fee of {fee} drops, where 1 to {MAX_FEE} are allowed"
            )));
        }
        if tx["SigningPubKey"].as_str() != Some("") {
            return Err(bad(
                "must have an empty SigningPubKey, as it's signed by several",
            ));
        }
        match tx["TransactionType"].as_str() {
            Some("Payment") => {
                let destination = tx["Destination"]
                    .as_str()
                    .ok_or_else(|| bad("pays no one"))?;
                account_id(destination)?;
                if destination == tx["Account"].as_str().unwrap_or_default() {
                    return Err(bad("pays the treasury itself"));
                }
                match tx["Amount"].as_str().and_then(drops) {
                    Some(d) if d > 0 && d <= MAX_DROPS => {}
                    _ => return Err(bad("pays no whole number of drops")),
                }
                if let Some(tag) = tx.get("DestinationTag")
                    && !tag.as_u64().is_some_and(|t| u32::try_from(t).is_ok())
                {
                    return Err(bad("has a destination tag that isn't one"));
                }
                if tx.get("TicketCount").is_some() {
                    return Err(bad("is a payment with a TicketCount"));
                }
            }
            Some("TicketCreate") => {
                let count = field_u64(&tx, "TicketCount")
                    .and_then(|c| u32::try_from(c).ok())
                    .ok_or_else(|| bad("makes no tickets"))?;
                check_count(count)?;
                if ["Destination", "Amount", "DestinationTag"]
                    .iter()
                    .any(|f| tx.get(*f).is_some())
                {
                    return Err(bad("is a TicketCreate with a payment's fields"));
                }
            }
            _ => return Err(bad("isn't a Payment or a TicketCreate")),
        }
        Ok(Proposal { tx })
    }

    /// The transaction, unsigned.
    pub fn tx(&self) -> &Value {
        &self.tx
    }

    /// The treasury the proposal is from.
    pub fn treasury(&self) -> &str {
        self.tx["Account"].as_str().unwrap_or_default()
    }

    /// The ticket it uses.
    pub fn ticket(&self) -> u32 {
        field_u64(&self.tx, "TicketSequence")
            .and_then(|t| u32::try_from(t).ok())
            .unwrap_or_default()
    }

    /// The fee it pays, in drops.
    pub fn fee(&self) -> u64 {
        self.tx["Fee"].as_str().and_then(drops).unwrap_or_default()
    }

    /// The proposal's ID: SHA-512Half of everything signed, in upper-case hex. Any change to the
    /// transaction changes it.
    pub fn id(&self) -> Result<String> {
        let encoded = encode_for_signing(&self.tx)
            .map_err(|e| Error::Invalid(format!("encoding the proposal: {e:?}")))?;
        let bytes =
            hex::decode(encoded).map_err(|_| Error::Invalid("the encoding isn't hex".into()))?;
        Ok(hex::encode_upper(&Sha512::digest(bytes)[..32]))
    }

    /// What `account` signs: the proposal prefixed `SMT\0`, followed by its account ID.
    fn signing_data(&self, account: &str) -> Result<Vec<u8>> {
        // xrpl-rust panics on an account that isn't an address, so it's checked first.
        account_id(account)?;
        let encoded = encode_for_multisigning(&self.tx, Cow::Borrowed(account))
            .map_err(|e| Error::Invalid(format!("encoding the proposal: {e:?}")))?;
        hex::decode(encoded).map_err(|_| Error::Invalid("the encoding isn't hex".into()))
    }

    /// The proposal in a sentence, for whoever signs it.
    pub fn describe(&self) -> String {
        let tx = &self.tx;
        let what = if tx["TransactionType"] == "Payment" {
            let tag = tx
                .get("DestinationTag")
                .map(|t| format!(" with destination tag {t}"))
                .unwrap_or_default();
            format!(
                "pay {} XRP to {}{tag}",
                xrp(tx["Amount"].as_str().and_then(drops).unwrap_or_default()),
                tx["Destination"].as_str().unwrap_or_default()
            )
        } else {
            format!("make {} more tickets", tx["TicketCount"])
        };
        format!(
            "{} {what}, with ticket {}, paying a fee of {} XRP",
            self.treasury(),
            self.ticket(),
            xrp(self.fee())
        )
    }
}

/// Drops written as XRP.
pub fn xrp(drops: u64) -> String {
    let whole = drops / 1_000_000;
    let part = drops % 1_000_000;
    if part == 0 {
        whole.to_string()
    } else {
        format!("{whole}.{part:06}")
            .trim_end_matches('0')
            .to_string()
    }
}

/// Signs a proposal with `seed`'s keys, on this machine. The signer is the account the keys are
/// the master keys of.
pub fn sign(proposal: &Proposal, seed: &str) -> Result<Signature> {
    let (public_key, private_key) = keys::derive(seed.trim())?;
    let account = derive_classic_address(&public_key)
        .map_err(|_| Error::Invalid("that isn't a valid seed".into()))?;
    let signature = keys::sign(&proposal.signing_data(&account)?, &private_key)?;
    Ok(Signature {
        account,
        public_key,
        signature,
        proposal: proposal.id()?,
    })
}

/// Checks a signature is `account`'s, by its master key, of this proposal as it is now.
pub fn check(proposal: &Proposal, s: &Signature) -> Result<()> {
    let id = proposal.id()?;
    if s.proposal != id {
        return Err(Error::Invalid(format!(
            "{} signed proposal {:.64}, and this one is {id}: it has changed since",
            s.account, s.proposal
        )));
    }
    let owner = derive_classic_address(&s.public_key)
        .map_err(|_| Error::Invalid(format!("{}'s public key isn't one", s.account)))?;
    if owner != s.account {
        return Err(Error::Invalid(format!(
            "the key {:.70} that signed for {} is {owner}'s",
            s.public_key, s.account
        )));
    }
    if !keys::verify(
        &proposal.signing_data(&s.account)?,
        &s.signature,
        &s.public_key,
    ) {
        return Err(Error::Invalid(format!(
            "{}'s signature isn't valid for this proposal",
            s.account
        )));
    }
    Ok(())
}

/// The weight of the signatures, each checked, from signers on the list, none twice.
pub fn weigh(proposal: &Proposal, signatures: &[Signature], list: &SignerList) -> Result<u32> {
    let mut seen = BTreeSet::new();
    for s in signatures {
        check(proposal, s)?;
        if list.weight_of(&s.account).is_none() {
            return Err(Error::Invalid(format!(
                "{} isn't on the treasury's signer list",
                s.account
            )));
        }
        if !seen.insert(s.account.as_str()) {
            return Err(Error::Invalid(format!("{} has signed twice", s.account)));
        }
    }
    Ok(list.weight(&seen.into_iter().collect::<Vec<_>>()))
}

/// The signed transaction, as its blob and hash, if the signatures' weight meets the list's
/// quorum. It doesn't check the fee, which needs the server's base fee: the `submit` command
/// checks it covers each signature, and the ledger refuses one that doesn't.
pub fn combine(
    proposal: &Proposal,
    signatures: &[Signature],
    list: &SignerList,
) -> Result<(String, String)> {
    list.check(proposal.treasury())?;
    let weight = weigh(proposal, signatures, list)?;
    if weight < list.quorum {
        return Err(Error::Invalid(format!(
            "the signatures weigh {weight}, short of the quorum of {}",
            list.quorum
        )));
    }
    assemble(proposal, signatures)
}

/// The transaction with these signatures, in the order the ledger requires, by account ID, as its
/// blob and hash. It checks nothing: [`combine`] checks first.
pub fn assemble(proposal: &Proposal, signatures: &[Signature]) -> Result<(String, String)> {
    let mut sorted: Vec<(&Signature, [u8; 20])> = signatures
        .iter()
        .map(|s| account_id(&s.account).map(|id| (s, id)))
        .collect::<Result<_>>()?;
    sorted.sort_by_key(|(_, id)| *id);
    let signers: Vec<Value> = sorted
        .iter()
        .map(|(s, _)| {
            json!({ "Signer": {
                "Account": s.account,
                "SigningPubKey": s.public_key,
                "TxnSignature": s.signature,
            } })
        })
        .collect();
    let mut tx = proposal.tx.clone();
    tx["Signers"] = Value::Array(signers);
    let blob =
        encode(&tx).map_err(|e| Error::Invalid(format!("encoding the transaction: {e:?}")))?;
    let hash = tx_hash(&blob)?;
    Ok((blob, hash))
}

/// A proposal and its signatures as a file holds them, in JSON.
pub fn to_file(proposal: &Proposal, signatures: &[Signature]) -> Result<Value> {
    let sigs: Vec<Value> = signatures
        .iter()
        .map(|s| {
            json!({
                "account": s.account,
                "public_key": s.public_key,
                "signature": s.signature,
                "proposal": s.proposal,
            })
        })
        .collect();
    Ok(json!({
        "id": proposal.id()?,
        "describes": proposal.describe(),
        "transaction": proposal.tx,
        "signatures": sigs,
    }))
}

/// Reads a proposal and its signatures from a file's JSON. Nothing is trusted: the proposal is
/// checked, and its ID worked out again.
pub fn from_file(file: &Value) -> Result<(Proposal, Vec<Signature>)> {
    let proposal = Proposal::from_tx(file["transaction"].clone())?;
    let bad = || Error::Invalid("a signature in the file isn't one".into());
    let mut signatures = Vec::new();
    for s in file["signatures"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default()
    {
        let get = |k: &str| {
            s.get(k)
                .and_then(Value::as_str)
                .map(String::from)
                .ok_or_else(bad)
        };
        let obj: &Map<String, Value> = s.as_object().ok_or_else(bad)?;
        if obj.len() != 4 {
            return Err(bad());
        }
        let s = Signature {
            account: get("account")?,
            public_key: get("public_key")?,
            signature: get("signature")?,
            proposal: get("proposal")?,
        };
        // Each field has the form it must, so nothing from the file reaches a message unchecked.
        let hex = |v: &str, lengths: std::ops::RangeInclusive<usize>| {
            lengths.contains(&v.len())
                && v.len().is_multiple_of(2)
                && v.bytes().all(|b| b.is_ascii_hexdigit())
        };
        if account_id(&s.account).is_err()
            || !hex(&s.public_key, 66..=66)
            || !hex(&s.signature, 2..=144)
            || !hex(&s.proposal, 64..=64)
        {
            return Err(bad());
        }
        signatures.push(s);
    }
    Ok((proposal, signatures))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::signers::Signer;

    const TREASURY: &str = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh";
    const DEST: &str = "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY";

    fn payment() -> Proposal {
        Proposal::payment(TREASURY, DEST, 2_500_000, Some(7), 12, 40).unwrap()
    }

    #[test]
    fn proposals_are_checked() {
        let p = payment();
        assert_eq!(p.treasury(), TREASURY);
        assert_eq!((p.ticket(), p.fee()), (12, 40));
        assert_eq!(
            p.describe(),
            format!(
                "{TREASURY} pay 2.5 XRP to {DEST} with destination tag 7, with ticket 12, paying a fee of 0.00004 XRP"
            )
        );
        let t = Proposal::tickets(TREASURY, 5, 13, 40).unwrap();
        assert!(t.describe().contains("make 5 more tickets, with ticket 13"));
        let bad = [
            (json!(5), "isn't a transaction"),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Memos": [] }),
                "has a field it shouldn't",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": "rBad" }),
                "isn't an address",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 5 }),
                "Sequence of 0",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0 }),
                "no ticket",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1 }),
                "no fee",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "1000001" }),
                "1 to 1000000",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "02AB" }),
                "empty SigningPubKey",
            ),
            (
                json!({ "TransactionType": "AccountSet", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "" }),
                "isn't a Payment",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "Destination": TREASURY, "Amount": "1" }),
                "pays the treasury itself",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "Destination": DEST, "Amount": "01" }),
                "no whole number of drops",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "Destination": DEST, "Amount": "1", "DestinationTag": -1 }),
                "destination tag",
            ),
            (
                json!({ "TransactionType": "Payment", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "Destination": DEST, "Amount": "1", "TicketCount": 1 }),
                "with a TicketCount",
            ),
            (
                json!({ "TransactionType": "TicketCreate", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "TicketCount": 251 }),
                "1 to 250",
            ),
            (
                json!({ "TransactionType": "TicketCreate", "Account": TREASURY, "Sequence": 0, "TicketSequence": 1, "Fee": "10", "SigningPubKey": "", "TicketCount": 1, "Amount": "1" }),
                "a payment's fields",
            ),
        ];
        for (tx, want) in bad {
            let err = Proposal::from_tx(tx.clone()).unwrap_err().to_string();
            assert!(err.contains(want), "{tx}: {err}");
        }
        assert!(Proposal::payment(TREASURY, DEST, 0, None, 1, 10).is_err());
        assert!(Proposal::payment(TREASURY, DEST, MAX_DROPS + 1, None, 1, 10).is_err());
        assert!(Proposal::tickets(TREASURY, 0, 1, 10).is_err());
        assert!(Proposal::payment(TREASURY, DEST, 1, None, 0, 10).is_err());
    }

    #[test]
    fn the_id_changes_with_anything_signed() {
        let id = payment().id().unwrap();
        assert_eq!(id.len(), 64);
        assert_eq!(
            id,
            payment().id().unwrap(),
            "the same proposal, the same ID"
        );
        for other in [
            Proposal::payment(TREASURY, DEST, 2_500_001, Some(7), 12, 40),
            Proposal::payment(TREASURY, DEST, 2_500_000, Some(8), 12, 40),
            Proposal::payment(TREASURY, DEST, 2_500_000, None, 12, 40),
            Proposal::payment(TREASURY, DEST, 2_500_000, Some(7), 13, 40),
            Proposal::payment(TREASURY, DEST, 2_500_000, Some(7), 12, 41),
            Proposal::payment(
                TREASURY,
                "rrrrrrrrrrrrrrrrrrrrBZbvji",
                2_500_000,
                Some(7),
                12,
                40,
            ),
        ] {
            assert_ne!(other.unwrap().id().unwrap(), id);
        }
    }

    #[test]
    fn fees_and_xrp() {
        assert_eq!(fee_for(10, 3), 40);
        assert_eq!(fee_for(u64::MAX, 3), u64::MAX);
        assert_eq!(
            (xrp(0), xrp(1), xrp(2_500_000), xrp(1_000_000)),
            ("0".into(), "0.000001".into(), "2.5".into(), "1".into())
        );
    }

    // Keys made with xrpld's wallet_propose, for the unit tests only.
    const SEEDS: [&str; 3] = [
        "snoPBrXtMeMyMHUVTgbuqAfg1SUTb",
        "sEdTM1uX8pu2do5XvTnutH6HsouMaM2",
        "shHM53KPZ87Gwdqarm1bAmPeXg8Tn",
    ];

    fn list_of(signatures: &[Signature], quorum: u32) -> SignerList {
        SignerList {
            signers: signatures
                .iter()
                .enumerate()
                .map(|(i, s)| Signer {
                    account: s.account.clone(),
                    weight: u16::try_from(i + 1).unwrap(),
                })
                .collect(),
            quorum,
        }
    }

    #[test]
    fn signatures_are_checked_and_combined() {
        let p = Proposal::payment(DEST, TREASURY, 1_000_000, None, 5, 40).unwrap();
        let sigs: Vec<Signature> = SEEDS.iter().map(|s| sign(&p, s).unwrap()).collect();
        for s in &sigs {
            check(&p, s).unwrap();
        }
        // Weights 1, 2 and 3.
        let list = list_of(&sigs, 4);
        assert_eq!(weigh(&p, &sigs[..2], &list).unwrap(), 3);
        let short = combine(&p, &sigs[..2], &list).unwrap_err().to_string();
        assert!(
            short.contains("weigh 3, short of the quorum of 4"),
            "{short}"
        );
        let (blob, hash) = combine(&p, &[sigs[2].clone(), sigs[0].clone()], &list).unwrap();
        assert_eq!(hash, tx_hash(&blob).unwrap());
        // The signers are in the order of their account IDs, whatever order they came in.
        let decoded = xrpl::core::binarycodec::decode(&blob).unwrap();
        let order: Vec<String> = decoded["Signers"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s["Signer"]["Account"].as_str().unwrap().to_string())
            .collect();
        let mut by_id = vec![sigs[0].account.clone(), sigs[2].account.clone()];
        by_id.sort_by_key(|a| account_id(a).unwrap());
        assert_eq!(order, by_id);
        assert_eq!(
            assemble(&p, &[sigs[0].clone(), sigs[2].clone()]).unwrap().0,
            blob,
            "any order, the same transaction"
        );
        // Twice, or from someone not on the list, doesn't count.
        let twice = combine(&p, &[sigs[2].clone(), sigs[2].clone()], &list)
            .unwrap_err()
            .to_string();
        assert!(twice.contains("signed twice"), "{twice}");
        let outsider = combine(&p, &sigs, &list_of(&sigs[1..], 1))
            .unwrap_err()
            .to_string();
        assert!(
            outsider.contains("isn't on the treasury's signer list"),
            "{outsider}"
        );
        // An unreachable quorum is refused before anything else.
        assert!(
            combine(&p, &sigs, &list_of(&sigs, 7))
                .unwrap_err()
                .to_string()
                .contains("can't be reached")
        );
    }

    #[test]
    fn a_changed_proposal_invalidates_its_signatures() {
        let p = Proposal::payment(DEST, TREASURY, 1_000_000, None, 5, 40).unwrap();
        let s = sign(&p, SEEDS[0]).unwrap();
        let changed = Proposal::payment(DEST, TREASURY, 9_000_000, None, 5, 40).unwrap();
        let err = check(&changed, &s).unwrap_err().to_string();
        assert!(err.contains("has changed since"), "{err}");
        // Claiming the new proposal's ID doesn't make the old signature fit it.
        let forged = Signature {
            proposal: changed.id().unwrap(),
            ..s.clone()
        };
        assert!(
            check(&changed, &forged)
                .unwrap_err()
                .to_string()
                .contains("isn't valid for this proposal")
        );
        // Nor does another account's key, or a key that isn't one.
        let other = sign(&p, SEEDS[1]).unwrap();
        let stolen = Signature {
            account: s.account.clone(),
            ..other
        };
        assert!(check(&p, &stolen).unwrap_err().to_string().contains("is r"));
        let junk = Signature {
            public_key: "02".into(),
            ..s.clone()
        };
        assert!(check(&p, &junk).is_err());
        assert!(sign(&p, "not a seed").is_err());
    }

    #[test]
    fn files_are_read_back_and_trusted_for_nothing() {
        let p = payment();
        let s = sign(&p, SEEDS[2]).unwrap();
        let file = to_file(&p, std::slice::from_ref(&s)).unwrap();
        assert_eq!(file["id"], p.id().unwrap());
        let (back, sigs) = from_file(&file).unwrap();
        assert_eq!((back, sigs), (p.clone(), vec![s]));
        let mut extra = file.clone();
        extra["signatures"][0]["note"] = json!("x");
        assert!(from_file(&extra).is_err());
        let mut missing = file.clone();
        missing["signatures"][0]
            .as_object_mut()
            .unwrap()
            .remove("signature");
        assert!(from_file(&missing).is_err());
        let mut edited = file;
        edited["transaction"]["Fee"] = json!("1000001");
        assert!(from_file(&edited).is_err());
        assert!(from_file(&json!({})).is_err());
        assert_eq!(
            from_file(&json!({ "transaction": p.tx() })).unwrap().1,
            vec![]
        );
    }
}
