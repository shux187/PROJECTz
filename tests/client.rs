//! The client against a fake server, for what a real one never sends: errors, answers about
//! another account, ledger or transaction, oversized answers, redirects, and endless pages.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};
use treasury::Error;
use treasury::ledger::{Ledger, Wallet};

const TREASURY: &str = "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY";
const GENESIS_SEED: &str = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb";

type Answer = Box<dyn Fn(&Value) -> String + Send>;

/// A bad answer: its name, what the server says to a method, and the error it should make.
type Case = (
    &'static str,
    Box<dyn Fn(&str) -> Option<Value> + Send + Sync>,
    &'static str,
);

/// A fake server answering each method with the result `answer` gives for its params, as a
/// JSON-RPC body, or a raw HTTP response if the string starts with "HTTP/". It serves one request
/// a connection, for as long as the test runs.
fn fake(answer: impl Fn(&str, &Value) -> Option<Value> + Send + Sync + 'static) -> Ledger {
    fake_raw(Box::new(move |req: &Value| {
        let method = req["method"].as_str().unwrap_or_default();
        let result = answer(method, &req["params"][0])
            .unwrap_or_else(|| json!({ "status": "error", "error": "unknownCmd" }));
        json!({ "result": result }).to_string()
    }))
}

fn fake_raw(answer: Answer) -> Ledger {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let answer = Arc::new(Mutex::new(answer));
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let answer = answer.clone();
            std::thread::spawn(move || {
                let mut reader = BufReader::new(&stream);
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 {
                        return;
                    }
                    if line == "\r\n" {
                        break;
                    }
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap_or(0);
                    }
                }
                let mut body = vec![0; length];
                if reader.read_exact(&mut body).is_err() {
                    return;
                }
                let req: Value = serde_json::from_slice(&body).unwrap_or_default();
                let out = (answer.lock().unwrap())(&req);
                let response = if out.starts_with("HTTP/") {
                    out
                } else {
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}",
                        out.len()
                    )
                };
                let _ = (&stream).write_all(response.as_bytes());
            });
        }
    });
    Ledger::new(&url, false).with_polling(Duration::from_millis(1), Duration::from_millis(300))
}

fn ok(mut fields: Value) -> Option<Value> {
    fields["status"] = json!("success");
    Some(fields)
}

fn validated() -> Option<Value> {
    ok(json!({ "ledger_index": 5, "validated": true, "ledger": { "close_time": 1000 } }))
}

/// account_info for the treasury in ledger 5, changed by `change`.
fn info(change: impl Fn(&mut Value)) -> Option<Value> {
    let mut v = json!({ "ledger_index": 5, "account_data": { "Account": TREASURY, "Balance": "1000", "Flags": 0x0010_0000 },
        "signer_lists": [{ "SignerQuorum": 1, "SignerEntries": [{ "SignerEntry": { "Account": "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh", "SignerWeight": 1 } }] }] });
    change(&mut v);
    ok(v)
}

fn tickets(objects: Value) -> Option<Value> {
    ok(json!({ "account": TREASURY, "ledger_index": 5, "account_objects": objects }))
}

#[test]
fn the_treasury_is_read_and_checked() {
    let l = fake(|method, _| match method {
        "ledger" => validated(),
        "account_info" => info(|_| {}),
        "account_objects" => tickets(
            json!([{ "LedgerEntryType": "Ticket", "Account": TREASURY, "TicketSequence": 9 },
            { "LedgerEntryType": "Ticket", "Account": TREASURY, "TicketSequence": 7 }]),
        ),
        _ => None,
    });
    let t = l.treasury(TREASURY).unwrap();
    assert_eq!(
        (t.ledger, t.balance, t.master_disabled, t.tickets),
        (5, 1000, true, vec![7, 9])
    );
    assert_eq!(t.signers.unwrap().quorum, 1);
    // An older server's answer, with the signer list in account_data.
    let older = fake(|method, _| match method {
        "ledger" => validated(),
        "account_info" => info(|v| {
            v["account_data"]["signer_lists"] = v["signer_lists"].take();
            v.as_object_mut().unwrap().remove("signer_lists");
        }),
        "account_objects" => tickets(json!([])),
        _ => None,
    });
    assert_eq!(older.treasury(TREASURY).unwrap().signers.unwrap().quorum, 1);
    let cases: Vec<Case> = vec![
        (
            "another account",
            Box::new(|m| {
                if m == "account_info" {
                    info(|v| {
                        v["account_data"]["Account"] = json!("rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh")
                    })
                } else {
                    None
                }
            }),
            "another account or ledger",
        ),
        (
            "another ledger",
            Box::new(|m| {
                if m == "account_info" {
                    info(|v| v["ledger_index"] = json!(6))
                } else {
                    None
                }
            }),
            "another account or ledger",
        ),
        (
            "no balance",
            Box::new(|m| {
                if m == "account_info" {
                    info(|v| v["account_data"]["Balance"] = json!("lots"))
                } else {
                    None
                }
            }),
            "no balance",
        ),
        (
            "two lists",
            Box::new(|m| {
                if m == "account_info" {
                    info(|v| {
                        let l = v["signer_lists"][0].clone();
                        v["signer_lists"] = json!([l.clone(), l]);
                    })
                } else {
                    None
                }
            }),
            "more than one signer list",
        ),
        (
            "a bad list",
            Box::new(|m| {
                if m == "account_info" {
                    info(|v| v["signer_lists"][0]["SignerQuorum"] = json!("x"))
                } else {
                    None
                }
            }),
            "the signer list has no quorum",
        ),
        (
            "another entry",
            Box::new(|m| match m {
                "account_info" => info(|_| {}),
                "account_objects" => {
                    tickets(json!([{ "LedgerEntryType": "Offer", "Account": TREASURY }]))
                }
                _ => None,
            }),
            "other than the account's tickets",
        ),
        (
            "a ticket with no number",
            Box::new(|m| match m {
                "account_info" => info(|_| {}),
                "account_objects" => {
                    tickets(json!([{ "LedgerEntryType": "Ticket", "Account": TREASURY }]))
                }
                _ => None,
            }),
            "a ticket with no number",
        ),
        (
            "another account's tickets",
            Box::new(|m| match m {
                "account_info" => info(|_| {}),
                "account_objects" => ok(
                    json!({ "account": "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh", "ledger_index": 5 }),
                ),
                _ => None,
            }),
            "another account or ledger",
        ),
        (
            "endless pages",
            Box::new(|m| match m {
                "account_info" => info(|_| {}),
                "account_objects" => ok(
                    json!({ "account": TREASURY, "ledger_index": 5, "account_objects": [], "marker": "again" }),
                ),
                _ => None,
            }),
            "more than 10 pages",
        ),
        (
            "an error",
            Box::new(|m| {
                if m == "account_info" {
                    Some(
                        json!({ "status": "error", "error": "actNotFound", "error_exception": "no such account" }),
                    )
                } else {
                    None
                }
            }),
            "account_info: actNotFound: no such account",
        ),
        (
            "a signer list the ledger wouldn't hold",
            Box::new(|m| match m {
                "account_info" => info(|v| {
                    v["signer_lists"][0]["SignerEntries"][0]["SignerEntry"]["Account"] =
                        json!(TREASURY);
                }),
                _ => None,
            }),
            "the signer list isn't one the ledger allows",
        ),
        (
            "33 signers",
            Box::new(|m| match m {
                "account_info" => info(|v| {
                    let e = v["signer_lists"][0]["SignerEntries"][0].clone();
                    v["signer_lists"][0]["SignerEntries"] = json!(vec![e; 33]);
                }),
                _ => None,
            }),
            "has 33 entries, more than the 32",
        ),
    ];
    for (name, answer, want) in cases {
        let l = fake(move |m, _| {
            if m == "ledger" {
                validated()
            } else {
                answer(m)
            }
        });
        let err = l.treasury(TREASURY).unwrap_err().to_string();
        assert!(err.contains(want), "{name}: {err}");
    }
    assert!(l.treasury("rBad").is_err());
}

#[test]
fn bad_answers_are_refused() {
    // Not a validated ledger, with an index and close time.
    for bad in [
        json!({ "ledger_index": 5, "ledger": { "close_time": 1 } }),
        json!({ "validated": true, "ledger": { "close_time": 1 } }),
        json!({ "ledger_index": 5, "validated": true }),
    ] {
        let l = fake(move |_, _| ok(bad.clone()));
        assert!(l.validated_ledger().is_err());
    }
    // A base fee missing, or too high.
    for (fee, want) in [
        (json!({}), "no base fee"),
        (
            json!({ "base_fee": "100001" }),
            "more than the most allowed",
        ),
    ] {
        let l = fake(move |_, _| ok(json!({ "drops": fee.clone() })));
        let err = l.base_fee().unwrap_err().to_string();
        assert!(err.contains(want), "{err}");
    }
    // Not JSON-RPC, too large, or a redirect, which isn't followed.
    let not_rpc = fake_raw(Box::new(|_| {
        "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\n<html>".into()
    }));
    assert!(
        not_rpc
            .call("ledger", json!({}))
            .unwrap_err()
            .to_string()
            .contains("isn't JSON-RPC (HTTP 200)")
    );
    let big = fake_raw(Box::new(|_| {
        let body = format!(
            "{{\"result\":{{\"status\":\"success\",\"x\":\"{}\"}}}}",
            "a".repeat(9 << 20)
        );
        format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
    }));
    let err = big.call("ledger", json!({})).unwrap_err().to_string();
    assert!(err.contains("the answer is over 8 MiB"), "{err}");
    let redirect = fake_raw(Box::new(|_| {
        "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:9/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".into()
    }));
    let err = redirect.call("ledger", json!({})).unwrap_err().to_string();
    assert!(err.contains("HTTP 307"), "{err}");
    let no_result = fake_raw(Box::new(|_| {
        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".into()
    }));
    assert!(
        no_result
            .call("ledger", json!({}))
            .unwrap_err()
            .to_string()
            .contains("no result")
    );
    assert!(
        Ledger::new("http://127.0.0.1:9", false)
            .call("ledger", json!({}))
            .is_err()
    );
}

/// A server that takes a transaction with `engine`, and then answers tx with `tx`.
fn sender(
    engine: &'static str,
    tx: impl Fn(&Value) -> Option<Value> + Send + Sync + 'static,
) -> Ledger {
    fake(move |method, params| match method {
        "account_info" => {
            ok(json!({ "account_data": { "Account": params["account"], "Sequence": 3 } }))
        }
        "fee" => ok(json!({ "drops": { "base_fee": "10" } })),
        "ledger_current" => ok(json!({ "ledger_current_index": 6 })),
        "submit" => ok(json!({ "engine_result": engine, "engine_result_message": "a message" })),
        "tx" => tx(params),
        "ledger" => {
            ok(json!({ "ledger_index": 100, "validated": true, "ledger": { "close_time": 1 } }))
        }
        _ => None,
    })
}

#[test]
fn transactions_are_followed_to_the_end() {
    let wallet = Wallet::from_seed(GENESIS_SEED).unwrap();
    let pay = || json!({ "TransactionType": "Payment", "Destination": TREASURY, "Amount": "1" });
    let echo = |code: &'static str| {
        move |p: &Value| {
            ok(
                json!({ "hash": p["transaction"], "validated": true, "ledger_index": 7, "meta": { "TransactionResult": code } }),
            )
        }
    };
    let outcome = sender("tesSUCCESS", echo("tesSUCCESS"))
        .submit(&wallet, pay())
        .unwrap();
    assert_eq!((outcome.code.as_str(), outcome.ledger), ("tesSUCCESS", 7));
    match sender("tecUNFUNDED_PAYMENT", echo("tecUNFUNDED_PAYMENT")).submit(&wallet, pay()) {
        Err(Error::Refused { code, .. }) => assert_eq!(code, "tecUNFUNDED_PAYMENT"),
        other => panic!("{other:?}"),
    }
    match sender("temBAD_AMOUNT", echo("tesSUCCESS")).submit(&wallet, pay()) {
        Err(Error::Refused { code, message }) => assert_eq!(
            (code.as_str(), message.as_str()),
            ("temBAD_AMOUNT", "a message")
        ),
        other => panic!("{other:?}"),
    }
    // An answer about another transaction.
    let other = sender("tesSUCCESS", |_| {
        ok(json!({ "hash": "00", "validated": true }))
    });
    assert!(
        other
            .submit(&wallet, pay())
            .unwrap_err()
            .to_string()
            .contains("another transaction")
    );
    // Never validated: expired once its last ledger has passed, as the validated ledger is 100.
    let never = sender("terQUEUED", |_| {
        Some(json!({ "status": "error", "error": "txnNotFound" }))
    });
    match never.submit(&wallet, pay()) {
        Err(Error::Refused { code, .. }) => assert_eq!(code, "expired"),
        other => panic!("{other:?}"),
    }
    // A multi-signed one has no last ledger, and the wait runs out.
    let err = never.send("1200", "AB", None).unwrap_err().to_string();
    assert!(err.contains("isn't validated yet"), "{err}");
    // A sequence from an answer about another account isn't used.
    let elsewhere = fake(|m, _| {
        if m == "account_info" {
            ok(json!({ "account_data": { "Account": TREASURY, "Sequence": 3 } }))
        } else {
            None
        }
    });
    assert!(
        elsewhere
            .submit(&wallet, pay())
            .unwrap_err()
            .to_string()
            .contains("another account")
    );
}
