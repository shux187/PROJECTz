//! Weighted signer lists, checked as xrpld 3.4.1 checks a SignerListSet, so a list it would refuse
//! is refused before anything is sent, and the quorum can always be reached.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use crate::address::account_id;
use crate::{Error, Result};

/// The most signers a list may have, with the ExpandedSignerList amendment.
pub const MAX_SIGNERS: usize = 32;

/// One signer, and how much their signature counts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Signer {
    pub account: String,
    pub weight: u16,
}

impl Signer {
    /// Reads a signer written as `ADDRESS:WEIGHT`.
    pub fn parse(s: &str) -> Result<Signer> {
        let bad = || Error::Invalid(format!("{s:.80?} isn't ADDRESS:WEIGHT"));
        let (account, weight) = s.split_once(':').ok_or_else(bad)?;
        let weight = weight.parse().map_err(|_| bad())?;
        account_id(account)?;
        Ok(Signer {
            account: account.to_string(),
            weight,
        })
    }
}

/// Who can sign for an account, and how much weight a transaction needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SignerList {
    pub signers: Vec<Signer>,
    pub quorum: u32,
}

impl SignerList {
    /// Checks the list as xrpld would for `owner`'s SignerListSet: 1 to 32 signers, each a valid
    /// address other than the owner's, none twice, each weighing at least 1, and a quorum of at
    /// least 1 that all of them together can reach.
    pub fn check(&self, owner: &str) -> Result<()> {
        if self.signers.is_empty() || self.signers.len() > MAX_SIGNERS {
            return Err(Error::Invalid(format!(
                "a signer list has 1 to {MAX_SIGNERS} signers, not {}",
                self.signers.len()
            )));
        }
        let mut seen = BTreeSet::new();
        for s in &self.signers {
            account_id(&s.account)?;
            if s.account == owner {
                return Err(Error::Invalid(format!(
                    "{} can't sign for itself",
                    s.account
                )));
            }
            if !seen.insert(&s.account) {
                return Err(Error::Invalid(format!("{} is listed twice", s.account)));
            }
            if s.weight == 0 {
                return Err(Error::Invalid(format!(
                    "{} has a weight of 0, which counts for nothing",
                    s.account
                )));
            }
        }
        if self.quorum == 0 {
            return Err(Error::Invalid("a quorum is at least 1".into()));
        }
        if self.quorum > self.total() {
            return Err(Error::Invalid(format!(
                "a quorum of {} can't be reached: all the signers together weigh {}",
                self.quorum,
                self.total()
            )));
        }
        Ok(())
    }

    /// The weight of every signer together.
    pub fn total(&self) -> u32 {
        self.signers.iter().map(|s| u32::from(s.weight)).sum()
    }

    /// The combined weight of some accounts: each listed one counted once, others not at all.
    pub fn weight<S: AsRef<str>>(&self, accounts: &[S]) -> u32 {
        let distinct: BTreeSet<&str> = accounts.iter().map(AsRef::as_ref).collect();
        self.signers
            .iter()
            .filter(|s| distinct.contains(s.account.as_str()))
            .map(|s| u32::from(s.weight))
            .sum()
    }

    /// A signer's weight, if they're on the list.
    pub fn weight_of(&self, account: &str) -> Option<u16> {
        self.signers
            .iter()
            .find(|s| s.account == account)
            .map(|s| s.weight)
    }

    /// The SignerListSet that makes this the owner's list, checked first.
    pub fn set_tx(&self, owner: &str) -> Result<Value> {
        self.check(owner)?;
        let entries: Vec<Value> = self
            .signers
            .iter()
            .map(|s| json!({ "SignerEntry": { "Account": s.account, "SignerWeight": s.weight } }))
            .collect();
        Ok(json!({
            "TransactionType": "SignerListSet",
            "SignerQuorum": self.quorum,
            "SignerEntries": entries,
        }))
    }

    /// Reads a list as account_info gives it, with signer_lists.
    pub fn from_ledger(list: &Value) -> Result<SignerList> {
        let bad = |why: &str| Error::Server(format!("the signer list {why}"));
        let quorum = list["SignerQuorum"]
            .as_u64()
            .and_then(|q| u32::try_from(q).ok())
            .ok_or_else(|| bad("has no quorum"))?;
        let entries = list["SignerEntries"]
            .as_array()
            .ok_or_else(|| bad("has no entries"))?;
        if entries.len() > MAX_SIGNERS {
            return Err(bad(&format!(
                "has {} entries, more than the {MAX_SIGNERS} the ledger allows",
                entries.len()
            )));
        }
        let mut signers = Vec::with_capacity(entries.len());
        for e in entries {
            let account = e["SignerEntry"]["Account"]
                .as_str()
                .ok_or_else(|| bad("has an entry with no account"))?;
            let weight = e["SignerEntry"]["SignerWeight"]
                .as_u64()
                .and_then(|w| u16::try_from(w).ok())
                .ok_or_else(|| bad("has an entry with no weight"))?;
            account_id(account).map_err(|_| bad("has an entry that isn't an address"))?;
            signers.push(Signer {
                account: account.to_string(),
                weight,
            });
        }
        Ok(SignerList { signers, quorum })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OWNER: &str = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh";
    const A: &str = "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY";
    const B: &str = "rrrrrrrrrrrrrrrrrrrrBZbvji";
    const C: &str = "rrrrrrrrrrrrrrrrrrrrrhoLvTp";

    fn list(signers: &[(&str, u16)], quorum: u32) -> SignerList {
        SignerList {
            signers: signers
                .iter()
                .map(|(a, w)| Signer {
                    account: a.to_string(),
                    weight: *w,
                })
                .collect(),
            quorum,
        }
    }

    #[test]
    fn lists_the_ledger_refuses_are_refused() {
        let cases = [
            (list(&[], 1), "1 to 32 signers"),
            (
                list(&[(A, 2), (B, 3)], 6),
                "can't be reached: all the signers together weigh 5",
            ),
            (list(&[(A, 0), (B, 3)], 1), "weight of 0"),
            (list(&[(OWNER, 1)], 1), "can't sign for itself"),
            (list(&[(A, 1), (A, 1)], 1), "listed twice"),
            (list(&[(A, 1)], 0), "at least 1"),
            (list(&[("rBad", 1)], 1), "isn't an address"),
        ];
        for (l, want) in cases {
            let err = l.check(OWNER).unwrap_err().to_string();
            assert!(err.contains(want), "{l:?}: {err}");
            assert!(l.set_tx(OWNER).is_err());
        }
        let many: Vec<String> = (0..33u8)
            .map(|i| {
                let mut id = [0u8; 20];
                id[0] = i + 1;
                xrpl::core::addresscodec::encode_classic_address(&id).unwrap()
            })
            .collect();
        let too_many = SignerList {
            signers: many
                .iter()
                .map(|a| Signer {
                    account: a.clone(),
                    weight: 1,
                })
                .collect(),
            quorum: 1,
        };
        assert!(
            too_many
                .check(OWNER)
                .unwrap_err()
                .to_string()
                .contains("not 33")
        );
        let mut most = too_many.clone();
        most.signers.pop();
        assert!(most.check(OWNER).is_ok());
    }

    #[test]
    fn weights() {
        let l = list(&[(A, 3), (B, 2), (C, 1)], 5);
        assert!(l.check(OWNER).is_ok());
        assert_eq!(l.total(), 6);
        assert_eq!(l.weight(&[A, B]), 5);
        assert_eq!(
            l.weight(&[A, A, OWNER]),
            3,
            "counted once, and outsiders not at all"
        );
        assert_eq!(l.weight::<&str>(&[]), 0);
        assert_eq!(l.weight_of(C), Some(1));
        assert_eq!(l.weight_of(OWNER), None);
        let max = list(&[(A, u16::MAX), (B, u16::MAX)], 2 * u32::from(u16::MAX));
        assert!(
            max.check(OWNER).is_ok(),
            "the heaviest list doesn't overflow"
        );
    }

    #[test]
    fn the_transaction_and_reading_it_back() {
        let l = list(&[(A, 3), (B, 2)], 4);
        let tx = l.set_tx(OWNER).unwrap();
        assert_eq!(tx["SignerQuorum"], 4);
        assert_eq!(tx["SignerEntries"][1]["SignerEntry"]["Account"], B);
        assert_eq!(SignerList::from_ledger(&tx).unwrap(), l);
        for bad in [
            json!({}),
            json!({ "SignerQuorum": 1 }),
            json!({ "SignerQuorum": 1, "SignerEntries": [{ "SignerEntry": { "SignerWeight": 1 } }] }),
            json!({ "SignerQuorum": 1, "SignerEntries": [{ "SignerEntry": { "Account": A } }] }),
            json!({ "SignerQuorum": 1, "SignerEntries": [{ "SignerEntry": { "Account": "rBad", "SignerWeight": 1 } }] }),
            json!({ "SignerQuorum": 1, "SignerEntries": [{ "SignerEntry": { "Account": A, "SignerWeight": 70000 } }] }),
        ] {
            assert!(SignerList::from_ledger(&bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn signers_are_read() {
        assert_eq!(
            Signer::parse(&format!("{A}:3")).unwrap(),
            Signer {
                account: A.into(),
                weight: 3
            }
        );
        for bad in [
            A.to_string(),
            format!("{A}:"),
            format!("{A}:x"),
            format!("{A}:70000"),
            "rBad:1".into(),
        ] {
            assert!(Signer::parse(&bad).is_err(), "{bad}");
        }
    }
}
