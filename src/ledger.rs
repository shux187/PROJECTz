//! The ledger: a wallet that signs the treasury's own setup on this machine, and a JSON-RPC client
//! that reads the treasury, sends transactions, and follows each one until it's in a validated
//! ledger.

use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use sha2::{Digest, Sha512};
use xrpl::core::binarycodec::{encode, encode_for_signing};
use xrpl::core::keypairs;

use crate::address::account_id;
use crate::signers::SignerList;
use crate::{Error, keys};

/// Responses over this size are refused, so a hostile server can't exhaust memory.
const MAX_RESPONSE: u64 = 8 << 20;

/// How many ledgers past the current one a single-signed transaction may wait to be included.
const LEDGER_OFFSET: u64 = 20;

/// How many tickets to ask for at a time, and the most pages of them to read.
const PAGE_SIZE: u64 = 400;
const MAX_PAGES: usize = 10;

/// The most base fee accepted from the server, in drops: 0.1 XRP. The server suggests the fee
/// that the setup's transactions pay and that proposals are priced from, so this stops a hostile
/// one making them cost more than they should.
pub const MAX_BASE_FEE: u64 = 100_000;

/// The flag an account has once its master key is disabled.
const LSF_DISABLE_MASTER: u64 = 0x0010_0000;

/// An account's keys, derived from its seed. The seed itself isn't kept.
pub struct Wallet {
    pub address: String,
    pub public_key: String,
    private_key: String,
}

impl std::fmt::Debug for Wallet {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never the private key.
        f.debug_struct("Wallet")
            .field("address", &self.address)
            .finish_non_exhaustive()
    }
}

impl Wallet {
    /// Derives the keys from a seed: `sEd...` for Ed25519, anything else for secp256k1.
    pub fn from_seed(seed: &str) -> Result<Wallet, Error> {
        let (public_key, private_key) = keys::derive(seed.trim())?;
        let address = keypairs::derive_classic_address(&public_key)
            .map_err(|_| Error::Invalid("that isn't a valid seed".into()))?;
        Ok(Wallet {
            address,
            public_key,
            private_key,
        })
    }

    /// Signs a prepared transaction, returning its blob and hash.
    pub fn sign(&self, tx: &mut Value) -> Result<(String, String), Error> {
        tx["SigningPubKey"] = json!(self.public_key);
        let for_signing = encode_for_signing(&*tx)
            .map_err(|e| Error::Invalid(format!("encoding the transaction: {e:?}")))?;
        let bytes = hex::decode(for_signing)
            .map_err(|_| Error::Invalid("the encoding isn't hex".into()))?;
        let signature = keys::sign(&bytes, &self.private_key)?;
        tx["TxnSignature"] = json!(signature);
        let blob =
            encode(&*tx).map_err(|e| Error::Invalid(format!("encoding the transaction: {e:?}")))?;
        Ok((blob.clone(), tx_hash(&blob)?))
    }
}

/// A signed transaction's hash: SHA-512Half of the prefix `TXN\0` and its blob.
pub fn tx_hash(blob: &str) -> Result<String, Error> {
    let bytes = hex::decode(blob).map_err(|_| Error::Invalid("the blob isn't hex".into()))?;
    let mut h = Sha512::new();
    h.update(*b"TXN\0");
    h.update(bytes);
    Ok(hex::encode_upper(&h.finalize()[..32]))
}

/// A transaction's outcome, once it's in a validated ledger.
#[derive(Clone, Debug)]
pub struct Outcome {
    pub hash: String,
    pub code: String,
    pub ledger: u64,
}

/// The treasury as a validated ledger holds it.
#[derive(Clone, Debug)]
pub struct Treasury {
    pub address: String,
    pub ledger: u64,
    pub balance: u64,
    /// Its signer list, if it has one.
    pub signers: Option<SignerList>,
    /// Whether its master key is disabled, so only its signers can sign for it.
    pub master_disabled: bool,
    /// Its tickets' numbers, lowest first.
    pub tickets: Vec<u32>,
}

/// A JSON-RPC client for one server. In standalone mode, nothing closes ledgers by itself, so it
/// closes one after each submission.
pub struct Ledger {
    url: String,
    agent: ureq::Agent,
    standalone: bool,
    poll: Duration,
    timeout: Duration,
}

fn rpc_code(e: &Error) -> Option<&str> {
    match e {
        Error::Rpc { code, .. } => Some(code),
        _ => None,
    }
}

impl Ledger {
    /// A client for the server at `url`. Set `standalone` for a server run with `--standalone`.
    pub fn new(url: &str, standalone: bool) -> Ledger {
        let agent = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(30)))
            .http_status_as_error(false)
            // A redirect would send a signed transaction somewhere the operator didn't name.
            .max_redirects(0)
            .build()
            .new_agent();
        Ledger {
            url: url.to_string(),
            agent,
            standalone,
            poll: Duration::from_secs(1),
            timeout: Duration::from_secs(120),
        }
    }

    /// Sets how often to look for a submitted transaction, and how long to keep looking.
    pub fn with_polling(mut self, poll: Duration, timeout: Duration) -> Ledger {
        self.poll = poll;
        self.timeout = timeout;
        self
    }

    /// Makes one request, and returns its result, or the server's error as an error.
    pub fn call(&self, method: &str, params: Value) -> Result<Value, Error> {
        let body = json!({ "method": method, "params": [params] });
        let mut resp = self
            .agent
            .post(&self.url)
            .header("Content-Type", "application/json")
            .send_json(&body)
            .map_err(|e| Error::Server(format!("{method}: {e}")))?;
        let status = resp.status().as_u16();
        let raw = resp
            .body_mut()
            .with_config()
            .limit(MAX_RESPONSE)
            .read_to_vec()
            .map_err(|e| match e {
                ureq::Error::BodyExceedsLimit(_) => Error::Server(format!(
                    "{method}: the answer is over {} MiB",
                    MAX_RESPONSE >> 20
                )),
                e => Error::Server(format!("{method}: {e}")),
            })?;
        let value: Value = serde_json::from_slice(&raw).map_err(|e| {
            Error::Server(format!(
                "{method}: the answer isn't JSON-RPC (HTTP {status}): {e}"
            ))
        })?;
        let result = value
            .get("result")
            .cloned()
            .ok_or_else(|| Error::Server(format!("{method}: no result (HTTP {status})")))?;
        if result.get("status").and_then(Value::as_str) == Some("error")
            || result.get("error").is_some()
        {
            return Err(Error::Rpc {
                method: method.to_string(),
                code: result
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("unknown")
                    .to_string(),
                // xrpld gives its reason for refusing a transaction it can't send, such as one
                // whose signatures don't check, as error_exception.
                message: ["error_message", "error_exception"]
                    .iter()
                    .filter_map(|k| result.get(*k).and_then(Value::as_str))
                    .find(|m| !m.is_empty())
                    .unwrap_or("")
                    .to_string(),
            });
        }
        Ok(result)
    }

    /// Closes the current ledger on a standalone server.
    pub fn accept(&self) -> Result<(), Error> {
        self.call("ledger_accept", json!({})).map(|_| ())
    }

    /// The latest validated ledger's index and close time.
    pub fn validated_ledger(&self) -> Result<(u64, u32), Error> {
        let res = self.call("ledger", json!({ "ledger_index": "validated" }))?;
        let index = res["ledger_index"].as_u64().filter(|i| *i > 0);
        let close = res["ledger"]["close_time"]
            .as_u64()
            .and_then(|t| u32::try_from(t).ok());
        match (index, close, res["validated"].as_bool()) {
            (Some(index), Some(close), Some(true)) => Ok((index, close)),
            _ => Err(Error::Server(
                "ledger: the answer isn't a validated ledger, with its index and close time".into(),
            )),
        }
    }

    /// The base fee for one signature, in drops.
    pub fn base_fee(&self) -> Result<u64, Error> {
        let res = self.call("fee", json!({}))?;
        let fee = res["drops"]["base_fee"]
            .as_str()
            .and_then(|s| s.parse::<u64>().ok())
            .filter(|f| *f > 0)
            .ok_or_else(|| Error::Server("fee: no base fee".into()))?;
        if fee > MAX_BASE_FEE {
            return Err(Error::Server(format!(
                "fee: the server asks a base fee of {fee} drops, more than the most allowed, {MAX_BASE_FEE}"
            )));
        }
        Ok(fee)
    }

    /// Reads the treasury in the latest validated ledger: its balance, signer list, whether its
    /// master key is disabled, and its tickets.
    pub fn treasury(&self, address: &str) -> Result<Treasury, Error> {
        account_id(address)?;
        let (index, _) = self.validated_ledger()?;
        let info = self.call(
            "account_info",
            json!({ "account": address, "ledger_index": index, "signer_lists": true }),
        )?;
        let data = &info["account_data"];
        if data["Account"].as_str() != Some(address) || info["ledger_index"].as_u64() != Some(index)
        {
            return Err(Error::Server(
                "account_info: the answer is about another account or ledger".into(),
            ));
        }
        let balance = data["Balance"]
            .as_str()
            .and_then(|b| b.parse().ok())
            .ok_or_else(|| Error::Server("account_info: no balance".into()))?;
        let flags = data["Flags"].as_u64().unwrap_or_default();
        // The signer lists are in account_data in older answers, and beside it in newer ones.
        let lists = info
            .get("signer_lists")
            .or_else(|| data.get("signer_lists"))
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let signers = match lists.as_slice() {
            [] => None,
            [list] => {
                let list = SignerList::from_ledger(list)?;
                // The ledger only holds a list that passes its rules, so one that doesn't is the
                // server's.
                list.check(address).map_err(|e| {
                    Error::Server(format!(
                        "account_info: the signer list isn't one the ledger allows: {e}"
                    ))
                })?;
                Some(list)
            }
            _ => {
                return Err(Error::Server(
                    "account_info: more than one signer list".into(),
                ));
            }
        };
        Ok(Treasury {
            address: address.to_string(),
            ledger: index,
            balance,
            signers,
            master_disabled: flags & LSF_DISABLE_MASTER != 0,
            tickets: self.tickets(address, index)?,
        })
    }

    /// The account's tickets in ledger `index`, lowest first.
    fn tickets(&self, address: &str, index: u64) -> Result<Vec<u32>, Error> {
        let mut out = Vec::new();
        let mut marker: Option<Value> = None;
        for _ in 0..MAX_PAGES {
            let mut params = json!({ "account": address, "type": "ticket", "ledger_index": index, "limit": PAGE_SIZE });
            if let Some(m) = &marker {
                params["marker"] = m.clone();
            }
            let res = self.call("account_objects", params)?;
            if res["account"].as_str() != Some(address)
                || res["ledger_index"].as_u64() != Some(index)
            {
                return Err(Error::Server(
                    "account_objects: the answer is about another account or ledger".into(),
                ));
            }
            for o in res["account_objects"]
                .as_array()
                .map(Vec::as_slice)
                .unwrap_or_default()
            {
                if o["LedgerEntryType"] != "Ticket" || o["Account"].as_str() != Some(address) {
                    return Err(Error::Server(
                        "account_objects: something other than the account's tickets".into(),
                    ));
                }
                let t = o["TicketSequence"]
                    .as_u64()
                    .and_then(|t| u32::try_from(t).ok())
                    .ok_or_else(|| {
                        Error::Server("account_objects: a ticket with no number".into())
                    })?;
                out.push(t);
            }
            match res.get("marker") {
                Some(m) if !m.is_null() => marker = Some(m.clone()),
                _ => {
                    out.sort_unstable();
                    return Ok(out);
                }
            }
        }
        Err(Error::Server(format!(
            "account_objects: more than {MAX_PAGES} pages of tickets"
        )))
    }

    /// Fills in the sequence, fee and last ledger, signs with `wallet`, sends, and follows the
    /// transaction until it's in a validated ledger. Anything but tesSUCCESS is an error.
    pub fn submit(&self, wallet: &Wallet, mut tx: Value) -> Result<Outcome, Error> {
        tx["Account"] = json!(wallet.address);
        let info = self.call(
            "account_info",
            json!({ "account": wallet.address, "ledger_index": "current" }),
        )?;
        if info["account_data"]["Account"].as_str() != Some(wallet.address.as_str()) {
            return Err(Error::Server(
                "account_info: the answer is about another account".into(),
            ));
        }
        let sequence = info["account_data"]["Sequence"]
            .as_u64()
            .and_then(|s| u32::try_from(s).ok())
            .ok_or_else(|| Error::Server("account_info: no sequence".into()))?;
        tx["Sequence"] = json!(sequence);
        tx["Fee"] = json!(self.base_fee()?.to_string());
        let current = self.call("ledger_current", json!({}))?["ledger_current_index"]
            .as_u64()
            .ok_or_else(|| Error::Server("ledger_current: no index".into()))?;
        let last = current
            .checked_add(LEDGER_OFFSET)
            .ok_or_else(|| Error::Server("ledger_current: the index is out of range".into()))?;
        tx["LastLedgerSequence"] = json!(last);
        let (blob, hash) = wallet.sign(&mut tx)?;
        self.send(&blob, &hash, Some(last))
    }

    /// Sends a signed transaction, such as a multi-signed one, and follows it until it's in a
    /// validated ledger. A transaction with no last ledger, as a proposal has, is followed until
    /// it's validated or the wait runs out. Anything but tesSUCCESS is an error.
    pub fn send(&self, blob: &str, hash: &str, last: Option<u64>) -> Result<Outcome, Error> {
        let sub = self.call("submit", json!({ "tx_blob": blob }))?;
        let code = sub["engine_result"].as_str().unwrap_or_default();
        // tes and ter may still succeed, and tec ones are included, with a fee and a failure. The
        // rest mean it won't be in any ledger.
        if !(code.starts_with("tes") || code.starts_with("ter") || code.starts_with("tec")) {
            return Err(Error::Refused {
                code: code.to_string(),
                message: sub["engine_result_message"]
                    .as_str()
                    .unwrap_or_default()
                    .to_string(),
            });
        }
        let outcome = self.follow(hash, last)?;
        if outcome.code != "tesSUCCESS" {
            return Err(Error::Refused {
                code: outcome.code,
                message: format!("in transaction {hash}"),
            });
        }
        Ok(outcome)
    }

    /// The transaction's outcome if it's in a validated ledger, and `None` if it isn't yet.
    fn validated(&self, hash: &str) -> Result<Option<Outcome>, Error> {
        match self.call("tx", json!({ "transaction": hash })) {
            Ok(tx)
                if !tx["hash"]
                    .as_str()
                    .is_some_and(|h| h.eq_ignore_ascii_case(hash)) =>
            {
                Err(Error::Server(
                    "tx: the answer is about another transaction".into(),
                ))
            }
            Ok(tx) if tx["validated"].as_bool() == Some(true) => Ok(Some(Outcome {
                hash: hash.to_string(),
                code: tx["meta"]["TransactionResult"]
                    .as_str()
                    .unwrap_or_default()
                    .to_string(),
                ledger: tx["ledger_index"].as_u64().unwrap_or_default(),
            })),
            Ok(_) => Ok(None),
            Err(e) if rpc_code(&e) == Some("txnNotFound") => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Looks for the transaction until it's validated, until the validated ledger passes its last
    /// ledger, if it has one, or until the wait runs out.
    fn follow(&self, hash: &str, last: Option<u64>) -> Result<Outcome, Error> {
        let start = Instant::now();
        loop {
            if self.standalone {
                self.accept()?;
            }
            if let Some(outcome) = self.validated(hash)? {
                return Ok(outcome);
            }
            if let Some(last) = last
                && self.validated_ledger()?.0 > last
            {
                // It may have been validated in its last ledger, just after the look above.
                if let Some(outcome) = self.validated(hash)? {
                    return Ok(outcome);
                }
                return Err(Error::Refused {
                    code: "expired".into(),
                    message: "its last ledger passed without it".into(),
                });
            }
            if start.elapsed() > self.timeout {
                return Err(Error::Server(format!(
                    "transaction {hash} isn't validated yet; it may still be"
                )));
            }
            thread::sleep(self.poll);
        }
    }
}
