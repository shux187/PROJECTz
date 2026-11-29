//! The `treasury` command: sets up a treasury whose payments need enough weight of signers,
//! proposes payments, has each signer sign them offline, and sends them once the quorum is met.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

use clap::{Parser, Subcommand};
use serde_json::{Value, json};
use treasury::Error;
use treasury::ledger::{Ledger, Wallet};
use treasury::proposal::{self, Proposal, Signature, fee_for, xrp};
use treasury::signers::{Signer, SignerList};
use treasury::tickets::{MAX_TICKETS, check_count, reserve};

#[derive(Parser)]
#[command(
    name = "treasury",
    version,
    about = "A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures collected offline and tickets so that payments can be made in any order.",
    after_help = "Seeds are read only from XRPL_SEED. Nothing is signed or sent to the ledger without --send, except that sign, which never touches the network, signs the file it's given."
)]
struct Cli {
    /// The server's JSON-RPC URL.
    #[arg(
        long,
        env = "XRPL_URL",
        default_value = "http://127.0.0.1:5005",
        global = true
    )]
    url: String,
    /// Close a ledger after each transaction, for a standalone server.
    #[arg(long, global = true)]
    standalone: bool,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Give the treasury a signer list, tickets, and optionally disable its master key, signed with
    /// its master key in XRPL_SEED.
    Setup {
        /// A signer, as ADDRESS:WEIGHT. Give one for each.
        #[arg(long = "signer", required = true)]
        signers: Vec<String>,
        /// The weight a transaction needs.
        #[arg(long)]
        quorum: u32,
        /// How many tickets to make, up to 250.
        #[arg(long)]
        tickets: Option<u32>,
        /// Disable the master key, so only the signers can sign for the treasury.
        #[arg(long)]
        disable_master: bool,
        /// Sign and send.
        #[arg(long)]
        send: bool,
    },
    /// The treasury's balance, signer list, master key and tickets.
    Show {
        #[arg(long)]
        treasury: String,
    },
    /// Write a proposal to a new file: a payment, or more tickets.
    Propose {
        #[arg(long)]
        treasury: String,
        /// Pay this many XRP.
        #[arg(long, requires = "to", conflicts_with = "tickets")]
        pay: Option<String>,
        /// The account to pay.
        #[arg(long)]
        to: Option<String>,
        /// The payment's destination tag.
        #[arg(long, requires = "pay")]
        tag: Option<u32>,
        /// Make this many more tickets instead.
        #[arg(long)]
        tickets: Option<u32>,
        /// The ticket to use. Without it, the lowest no proposal beside the new file has taken.
        #[arg(long)]
        ticket: Option<u32>,
        /// The file to write, which mustn't exist yet.
        #[arg(long)]
        out: PathBuf,
    },
    /// Sign a proposal with the seed in XRPL_SEED, on this machine, with no network.
    Sign { file: PathBuf },
    /// Each signature's check, and the weight so far against the quorum.
    Status { file: PathBuf },
    /// Combine the signatures, and with --send, send the payment.
    Submit {
        file: PathBuf,
        #[arg(long)]
        send: bool,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli) {
        Ok(code) => code,
        Err(e) => {
            eprintln!("treasury: {e}");
            ExitCode::FAILURE
        }
    }
}

fn seed() -> Result<String, Error> {
    std::env::var("XRPL_SEED")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| Error::Invalid("XRPL_SEED must hold the seed".into()))
}

fn ledger(cli: &Cli) -> Ledger {
    Ledger::new(&cli.url, cli.standalone)
        .with_polling(Duration::from_millis(500), Duration::from_secs(120))
}

fn run(cli: Cli) -> Result<ExitCode, Error> {
    match &cli.command {
        Command::Setup {
            signers,
            quorum,
            tickets,
            disable_master,
            send,
        } => {
            let wallet = Wallet::from_seed(&seed()?)?;
            let list = SignerList {
                signers: signers
                    .iter()
                    .map(|s| Signer::parse(s))
                    .collect::<Result<_, _>>()?,
                quorum: *quorum,
            };
            let mut steps = vec![("set the signer list", list.set_tx(&wallet.address)?)];
            if let Some(n) = tickets {
                check_count(*n)?;
                steps.push((
                    "make tickets",
                    json!({ "TransactionType": "TicketCreate", "TicketCount": n }),
                ));
            }
            if *disable_master {
                // asfDisableMaster. The ledger refuses it unless a signer list or regular key is set.
                steps.push((
                    "disable the master key",
                    json!({ "TransactionType": "AccountSet", "SetFlag": 4 }),
                ));
            }
            println!("treasury   {}", wallet.address);
            for (i, (why, tx)) in steps.iter().enumerate() {
                println!("{}. {why}\n   {tx}", i + 1);
            }
            if !send {
                println!("Not sent. --send signs and sends them.");
                return Ok(ExitCode::SUCCESS);
            }
            let l = ledger(&cli);
            for (i, (_, tx)) in steps.into_iter().enumerate() {
                let outcome = l.submit(&wallet, tx)?;
                println!("{}. validated, {}", i + 1, outcome.hash);
            }
            show(&l, &wallet.address)?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Show { treasury } => {
            show(&ledger(&cli), treasury)?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Propose {
            treasury,
            pay,
            to,
            tag,
            tickets,
            ticket,
            out,
        } => {
            let l = ledger(&cli);
            let t = l.treasury(treasury)?;
            let list = t
                .signers
                .ok_or_else(|| Error::Invalid(format!("{treasury} has no signer list")))?;
            let ticket = match ticket {
                Some(n) => {
                    if !t.tickets.contains(n) {
                        return Err(Error::Invalid(format!("{treasury} has no ticket {n}")));
                    }
                    *n
                }
                None => reserve(&t.tickets, &taken_beside(out))?,
            };
            // Enough for every signer on the list to sign.
            let fee = fee_for(l.base_fee()?, list.signers.len());
            let p = match (pay, to, tickets) {
                (Some(amount), Some(to), None) => {
                    Proposal::payment(treasury, to, drops(amount)?, *tag, ticket, fee)?
                }
                (None, None, Some(n)) => {
                    // The proposal uses one of the treasury's tickets, and makes n.
                    let after = t.tickets.len() - 1 + *n as usize;
                    if after > MAX_TICKETS as usize {
                        return Err(Error::Invalid(format!(
                            "{treasury} has {} tickets, and would have {after}, over the {MAX_TICKETS} an account may hold",
                            t.tickets.len()
                        )));
                    }
                    Proposal::tickets(treasury, *n, ticket, fee)?
                }
                _ => {
                    return Err(Error::Invalid(
                        "propose needs --pay and --to, or --tickets".into(),
                    ));
                }
            };
            write_new(out, &proposal::to_file(&p, &[])?)?;
            println!(
                "proposal   {}\n           {}\nwritten to {}",
                p.id()?,
                p.describe(),
                out.display()
            );
            println!(
                "quorum     {} of {}, from {} signers",
                list.quorum,
                list.total(),
                list.signers.len()
            );
            Ok(ExitCode::SUCCESS)
        }
        Command::Sign { file } => {
            let (p, mut sigs) = proposal::from_file(&read(file)?)?;
            // What's signed, in a sentence, before it's signed.
            println!("proposal   {}\n           {}", p.id()?, p.describe());
            let s = proposal::sign(&p, &seed()?)?;
            sigs.retain(|other| other.account != s.account);
            println!("signed by  {}", s.account);
            sigs.push(s);
            write_over(file, &proposal::to_file(&p, &sigs)?)?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Status { file } => {
            let (p, sigs) = proposal::from_file(&read(file)?)?;
            let list = ledger(&cli)
                .treasury(p.treasury())?
                .signers
                .ok_or_else(|| Error::Invalid(format!("{} has no signer list", p.treasury())))?;
            println!("proposal   {}\n           {}", p.id()?, p.describe());
            report(&p, &sigs, &list)
        }
        Command::Submit { file, send } => {
            let (p, sigs) = proposal::from_file(&read(file)?)?;
            let l = ledger(&cli);
            let t = l.treasury(p.treasury())?;
            let list = t
                .signers
                .ok_or_else(|| Error::Invalid(format!("{} has no signer list", p.treasury())))?;
            if !t.tickets.contains(&p.ticket()) {
                return Err(Error::Invalid(format!(
                    "{} no longer has ticket {}: it's been used, perhaps by another proposal",
                    p.treasury(),
                    p.ticket()
                )));
            }
            let (blob, hash) = proposal::combine(&p, &sigs, &list)?;
            // The ledger charges the base fee for each signature and one more.
            let needed = fee_for(l.base_fee()?, sigs.len());
            if p.fee() < needed {
                return Err(Error::Invalid(format!(
                    "the proposal pays a fee of {} drops, and {} signatures need {needed}: propose it again",
                    p.fee(),
                    sigs.len()
                )));
            }
            println!("proposal   {}\n           {}", p.id()?, p.describe());
            println!(
                "signed by  {} signers, weighing {} of the {} needed",
                sigs.len(),
                proposal::weigh(&p, &sigs, &list)?,
                list.quorum
            );
            println!("transaction {hash}");
            if !send {
                println!("Not sent. --send sends it.");
                return Ok(ExitCode::SUCCESS);
            }
            let outcome = l.send(&blob, &hash, None)?;
            println!("validated  in ledger {}", outcome.ledger);
            Ok(ExitCode::SUCCESS)
        }
    }
}

fn show(l: &Ledger, address: &str) -> Result<(), Error> {
    let t = l.treasury(address)?;
    println!("treasury   {}, in ledger {}", t.address, t.ledger);
    println!("balance    {} XRP", xrp(t.balance));
    match &t.signers {
        Some(list) => {
            println!("quorum     {} of {}", list.quorum, list.total());
            for s in &list.signers {
                println!("signer     {}, weighing {}", s.account, s.weight);
            }
        }
        None => println!("signers    none"),
    }
    println!(
        "master key {}",
        if t.master_disabled {
            "disabled: only the signers can sign"
        } else {
            "enabled: it can sign alone"
        }
    );
    let tickets: Vec<String> = t.tickets.iter().map(u32::to_string).collect();
    println!(
        "tickets    {}",
        if tickets.is_empty() {
            "none".into()
        } else {
            tickets.join(", ")
        }
    );
    Ok(())
}

/// Each signature's check, and the weight against the quorum. Exits 1 until `submit` would take the
/// file: until the quorum is met, and while any signature doesn't count, as `submit` refuses a file
/// with one.
fn report(p: &Proposal, sigs: &[Signature], list: &SignerList) -> Result<ExitCode, Error> {
    let mut good = Vec::new();
    let mut flawed = 0;
    for s in sigs {
        match proposal::check(p, s) {
            Ok(()) if good.contains(&s.account) => {
                println!("signature  {}: signed twice", s.account);
                flawed += 1;
            }
            Ok(()) => match list.weight_of(&s.account) {
                Some(w) => {
                    println!("signature  {}, weighing {w}: valid", s.account);
                    good.push(s.account.clone());
                }
                None => {
                    println!("signature  {}: not on the signer list", s.account);
                    flawed += 1;
                }
            },
            Err(e) => {
                println!("signature  {}: {e}", s.account);
                flawed += 1;
            }
        }
    }
    let weight = list.weight(&good);
    if flawed > 0 {
        println!(
            "weight     {weight} of the {} needed, from the valid signatures. Not ready: submit refuses a file with signatures that don't count, and {flawed} here don't",
            list.quorum
        );
        Ok(ExitCode::FAILURE)
    } else if weight >= list.quorum {
        println!(
            "weight     {weight} of the {} needed: ready to submit",
            list.quorum
        );
        Ok(ExitCode::SUCCESS)
    } else {
        println!(
            "weight     {weight} of the {} needed: {} more",
            list.quorum,
            list.quorum - weight
        );
        Ok(ExitCode::FAILURE)
    }
}

/// An amount of XRP, written with up to six decimals, in drops.
fn drops(text: &str) -> Result<u64, Error> {
    let bad = || {
        Error::Invalid(format!(
            "{text:.40?} isn't an amount of XRP, with up to 6 decimals"
        ))
    };
    let (whole, part) = text.split_once('.').unwrap_or((text, ""));
    if whole.is_empty()
        || part.len() > 6
        || !whole
            .bytes()
            .chain(part.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return Err(bad());
    }
    let whole: u64 = whole.parse().map_err(|_| bad())?;
    let part: u64 = format!("{part:0<6}").parse().map_err(|_| bad())?;
    whole
        .checked_mul(1_000_000)
        .and_then(|w| w.checked_add(part))
        .ok_or_else(bad)
}

fn read(file: &Path) -> Result<Value, Error> {
    let text =
        fs::read_to_string(file).map_err(|e| Error::Invalid(format!("{}: {e}", file.display())))?;
    serde_json::from_str(&text).map_err(|e| Error::Invalid(format!("{}: {e}", file.display())))
}

/// Writes a file that doesn't exist yet. It's written in full beside it first, then linked into
/// place, which fails if the file exists, so a failure leaves no half-written file.
fn write_new(file: &Path, v: &Value) -> Result<(), Error> {
    let tmp = written_beside(file, v)?;
    let linked = fs::hard_link(&tmp, file);
    let _ = fs::remove_file(&tmp);
    linked.map_err(|e| Error::Invalid(format!("{}: {e}", file.display())))
}

/// Writes over a file, through a new file beside it, so a failure leaves the old one whole.
fn write_over(file: &Path, v: &Value) -> Result<(), Error> {
    let tmp = written_beside(file, v)?;
    fs::rename(&tmp, file).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        Error::Invalid(format!("{}: {e}", file.display()))
    })
}

/// Writes `v` in full to a new file beside `file`, and returns its path.
fn written_beside(file: &Path, v: &Value) -> Result<PathBuf, Error> {
    use std::io::Write;
    let tmp = file.with_extension("json.part");
    let _ = fs::remove_file(&tmp);
    let failed = |e: std::io::Error| Error::Invalid(format!("{}: {e}", tmp.display()));
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)
        .map_err(failed)?;
    if let Err(e) = f
        .write_all(format!("{v:#}\n").as_bytes())
        .and_then(|()| f.sync_all())
    {
        drop(f);
        let _ = fs::remove_file(&tmp);
        return Err(failed(e));
    }
    Ok(tmp)
}

/// The tickets the proposals beside `out` have taken, from the files in its directory that are
/// proposals.
fn taken_beside(out: &Path) -> Vec<u32> {
    let dir = out
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter(|e| e.path().extension().is_some_and(|x| x == "json"))
        .filter_map(|e| read(&e.path()).ok())
        .filter_map(|v| proposal::from_file(&v).ok())
        .map(|(p, _)| p.ticket())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::drops;

    #[test]
    fn xrp_to_drops() {
        assert_eq!(drops("1").unwrap(), 1_000_000);
        assert_eq!(drops("2.5").unwrap(), 2_500_000);
        assert_eq!(drops("0.000001").unwrap(), 1);
        for bad in [
            "",
            ".5",
            "1.0000001",
            "-1",
            "1e3",
            "x",
            "18446744073709.551616",
        ] {
            assert!(drops(bad).is_err(), "{bad}");
        }
    }
}
