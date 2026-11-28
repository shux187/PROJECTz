# XRPL AMM Pool Analyzer

> P105 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p105-xrpl-amm-analyzer`

`ammlens` works out what trading with, and providing liquidity to, an XRP Ledger AMM pool costs and earns, exactly as the ledger works it out. Its quotes match `xrpld` to the drop, because it does the ledger's own arithmetic. It ports `Number`, xrpld's 16-digit decimal type, with every step rounded the way xrpld rounds it, and the AMM's formulas as xrpld 3.4.1 writes them. It also predicts the trading fee a vote leads to, and casts the vote, signed on this machine. It's a Go library and a command, tested against a real `xrpld` with Mainnet's amendments: every swap, deposit, withdrawal and vote it quotes is made on the ledger, and the results compared.

[![CI](https://github.com/shux187/projects/actions/workflows/ci.yml/badge.svg?branch=p105-xrpl-amm-analyzer)](https://github.com/shux187/projects/actions/workflows/ci.yml?query=branch%3Ap105-xrpl-amm-analyzer)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Go 1.27.4](https://img.shields.io/badge/go-1.27.4-00ADD8)](go.mod)
[![xrpld 3.4.1](https://img.shields.io/badge/xrpld-3.4.1-23292F)](testdata/xrpld-standalone.cfg)

## Features

- **Swaps quoted to the drop,** both ways round: what exactly *X* in delivers, and what exactly *Y* out costs. Each quote gives:
  - the price paid, against the pool's price before;
  - the price impact, from the swap's size and its fee;
  - the fee, at the pool's rate or the discounted rate of the auction slot's holder.
- **Depth:** quotes for a range of sizes, to show how the price moves.
- **Single-asset deposits and withdrawals,** quoted as the ledger works them out with fixAMMv1_3: the LP tokens, and the amount actually taken or paid, which can be a little less than asked for.
- **A position compared with holding,** split into what fees earned and what the price's move cost: the impermanent loss.
- **Fee votes:** the fee a vote would lead to, worked out from the eight vote slots and each voter's LP tokens as the ledger does, and the vote itself, signed here.
- **Refuses what it can't quote:** an empty pool, an asset that isn't in it, a swap for all of a balance, and one too small to deliver anything.

## Architecture

```mermaid
flowchart LR
  server[(xrpld, JSON-RPC)] -->|amm_info, account_lines| ledger[ledger.go: client]
  ledger --> pool[pool.go: pools and amounts]
  pool --> swap[swap.go: swapAssetIn, swapAssetOut]
  pool --> liquidity[liquidity.go: deposits, withdrawals, positions]
  pool --> vote[vote.go: applyVote]
  number[number.go: xrpld's Number] --> swap & liquidity & vote
  cli[cmd/ammlens] --> ledger & swap & liquidity & vote
  vote -->|AMMVote, signed here| server
```

| File | What it does |
|---|---|
| [`number.go`](number.go) | xrpld's `Number`, at the 16-digit scale Mainnet uses: guard digits, four rounding modes, and its quirks |
| [`pool.go`](pool.go) | Assets, amounts as the ledger keeps them, and pools as `amm_info` gives them |
| [`swap.go`](swap.go) | `swapAssetIn` and `swapAssetOut`, rounding step by step as xrpld does with fixAMMv1_1 |
| [`liquidity.go`](liquidity.go) | Equations 3, 4, 7 and 8 of the AMM's specification, with fixAMMv1_3's adjustments, and positions |
| [`vote.go`](vote.go) | `applyVote`'s weighted average, slot replacement and rounding |
| [`ledger.go`](ledger.go) | A JSON-RPC client that reads pools and LP holdings, and signs and follows a vote |
| [`cmd/ammlens`](cmd/ammlens/main.go) | The command |
| [`examples/market`](examples/market/main.go) | Stages a pool on a standalone server, for the example below |

Every formula follows xrpld 3.4.1's source: `include/xrpl/ledger/helpers/AMMHelpers.h`, `src/libxrpl/ledger/helpers/AMMHelpers.cpp`, `src/libxrpl/basics/Number.cpp` and the AMM transactors. Each function's comment names the one it ports.

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Go | 1.27.4 |
| Signing votes | [`xrpl-go`](https://github.com/Peersyst/xrpl-go), Peersyst's | 0.3.1 |
| Test ledger | `xrpld` in standalone mode, XRPLF's `rippleci/xrpld` image, pinned by digest, with Mainnet's 98 amendments | 3.4.1 |
| Lint | golangci-lint, with staticcheck and gosec | 2.15.0 |
| Security | gosec, govulncheck, OSV-Scanner, gitleaks | 2.30.0, 1.9.0, 2.7.1, 8.30.1 |

## Prerequisites

- Go 1.27.4 or later.
- For the integration tests and a local ledger: Docker.
- For a real network: a server with the pool, and for voting, an account holding the pool's LP tokens. Use the XRP Ledger's Testnet or Devnet for trying it out.

## Installation

```bash
git clone -b p105-xrpl-amm-analyzer --single-branch https://github.com/shux187/projects.git p105-xrpl-amm-analyzer
cd p105-xrpl-amm-analyzer
go build -trimpath -o ammlens ./cmd/ammlens
```

A local standalone ledger, with Mainnet's amendments, for trying it out without any network:

```bash
docker run -d --rm --name xrpld -p 127.0.0.1:5005:5005 \
  -v "$PWD/testdata/xrpld-standalone.cfg:/etc/xrpld/standalone.cfg:ro" \
  rippleci/xrpld@sha256:e77ed5a956a32842929d0a2f2c581cab88e2e72e1d9af7df7330938231364d03 \
  --standalone --start --conf /etc/xrpld/standalone.cfg
```

## Configuration

| Variable | Default | Description |
|---|---|---|
| `XRPL_URL` | `http://127.0.0.1:5005` | The server's JSON-RPC URL, or `--url` |
| `XRPL_SEED` | none | The voter's seed, for `vote`. Only ever read from the environment. An Ed25519 seed must be in its `sEd...` form |

A pool is named by its two assets: `XRP`, or a token as `CURRENCY.ISSUER`. Amounts are `VALUE:ASSET`, with XRP in XRP, such as `10:XRP` or `2.5:USD.rIssuer`. `--account ADDRESS` quotes at that account's fee, the discounted one if it holds the auction slot. `--standalone` closes a ledger after sending a vote, for a standalone server. Exit codes: 0 on success, 1 on failure, 2 for bad usage.

## Usage

A real session on the local standalone ledger. `examples/market` makes a pool of 10,000 XRP and 25,000 USD at a fee of 0.5%, as [scripts/demo.sh](scripts/demo.sh) does in CI:

```console
$ market --seed-file provider.seed
issuer    rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
provider  rheXovDWm1dmbUvtTNuwDLQYxS7UguB7eH, whose seed is in provider.seed
pool      10000 XRP and 25000 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR, at a fee of 0.5%

$ ammlens pool XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
pool       rE6EfLxbxq7yEa5qhb69Mv3ULiz1isU3Gz
balances   10000 XRP
           25000 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
LP tokens  15811388.30084189
fee        500 (0.5%)
price      1 XRP = 2.5000000000 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
vote       rheXovDWm1dmbUvtTNuwDLQYxS7UguB7eH for 500, with 100.000% of the LP tokens
auction    rheXovDWm1dmbUvtTNuwDLQYxS7UguB7eH pays 50
```

The pool's creator holds the auction slot at first, so it trades at a tenth of the fee. Quotes for swaps both ways round, and for a range of sizes:

```console
$ ammlens swap XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --in 100:XRP
in         100 XRP
out        246.2993217486 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
fee        0.500000 XRP, at 0.5%
price      2.4629932175 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR for each XRP, against 2.5000000000 before
impact     1.4803%

$ ammlens swap XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --out 100:USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
in         40.362455 XRP
out        100 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
fee        0.201812 XRP, at 0.5%
price      2.4775499905 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR for each XRP, against 2.5000000000 before
impact     0.8980%

$ ammlens depth XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --sizes 1:XRP,10:XRP,100:XRP,1000:XRP
1 XRP                        -> 2.48725251837 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR impact 0.5099%
10 XRP                       -> 24.85027397739 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR impact 0.5989%
100 XRP                      -> 246.2993217486 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR impact 1.4803%
1000 XRP                     -> 2262.39199636198 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR impact 9.5043%
```

Deposits and withdrawals of one asset, and a position against holding. The withdrawal pays a little less than the 250 USD asked for, as the ledger's fixAMMv1_3 rounding does:

```console
$ ammlens deposit XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --in 500:XRP
deposit    500 XRP
LP tokens  389484.86953219

$ ammlens withdraw XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --out 250:USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
withdraw   249.9999999999718 USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR
LP tokens  79453.21691272

$ ammlens position XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --deposited 10000:XRP,25000:USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --tokens 15811388.30084
worth      20000.000000 XRP, against 20000.000000 XRP held
change     +0.0000%
fees       +0.0000%
price      +0.0000% (impermanent loss)
```

A vote, predicted, then signed here and sent. `ammlens` fails if the ledger sets any fee but the one it predicted:

```console
$ XRPL_SEED=$(cat provider.seed) ammlens --standalone vote XRP USD.rnqqYCSyBUXZrE3MHp2GytKcLNHvFaLWZR --fee 300 --send
voter      rheXovDWm1dmbUvtTNuwDLQYxS7UguB7eH, with 15811388.30084189 LP tokens
fee        500 now, 300 after this vote
voted      B78084DCB0F55A3D9FEA1E232E360A9C987ADA8572FD705336E54BCDBFEDABCF
fee        300 on the ledger
```

The run's `position` lines printed `-0.0000%` before a fix that writes zero without a sign, which is shown here.

## API documentation

`go doc -all github.com/shux187/ammlens` documents all of it. In outline:

```go
l := ammlens.Dial(url)
p, err := l.Pool(ctx, ammlens.XRP, usd)             // amm_info, in the latest validated ledger
q, err := ammlens.SwapIn(p, in, p.TradingFee)       // q.Out, q.Price, q.Impact, q.Fee
q, err := ammlens.SwapOut(p, out, p.FeeFor(account, now))
d, err := ammlens.DepositSingle(p, in, p.TradingFee)    // d.Amount, d.Tokens
w, err := ammlens.WithdrawSingle(p, out, p.TradingFee)  // w.Amount, w.Tokens
o, err := ammlens.Evaluate(p, position)             // o.Change, o.FeesEarned, o.ImpermanentLoss
holdings, err := l.Holdings(ctx, p)
fee, err := ammlens.PredictVote(p, holdings, voter, tokens, 300)
hash, err := l.CastVote(ctx, seed, p, 300)
```

Amounts are held as the ledger holds them: whole drops for XRP, and a `Number` with a 16-digit mantissa for a token. `Number` is exported, with `Add`, `Sub`, `Mul`, `Div` and `Root2` each taking a rounding mode, for anyone checking the ledger's arithmetic themselves.

## Testing

```bash
gofmt -l .
go vet -tags integration ./...
go test -race ./...
# With the local ledger above running, one package at a time, as they fund accounts from one account:
XRPLD_URL=http://127.0.0.1:5005 go test -p 1 -tags integration ./...
XRPL_URL=http://127.0.0.1:5005 sh scripts/demo.sh
bash scripts/security.sh
bash scripts/fuzz.sh 60
```

- **Against xrpld 3.4.1, with Mainnet's amendments** ([integration_test.go](integration_test.go)). Every quote is made on the ledger, and the pool's balances and the delivered amount compared, to the drop:
  - 11 swaps in and 8 swaps out, XRP for a token and a token for XRP, from one drop to a quarter of the pool;
  - a swap too small to deliver anything, which the ledger refuses too;
  - 6 single-asset deposits and 6 withdrawals, of each asset;
  - 65 votes, each predicted and then signed here with xrpl-go, from 62 accounts with keys of both types, a full set of eight slots and its replacements included.
- **Number** ([number_test.go](number_test.go)): each rounding mode, for division, addition, subtraction, multiplication, square roots and conversion to whole drops, xrpld's quirks included.
- **The pool's favour** ([amm_test.go](amm_test.go)): over 4,000 random pools, no swap delivers more, or costs less, than the exact constant product, and no deposit or withdrawal lowers what an LP token is worth, beyond the ledger's precision. Fuzzing checks swaps the same way, for any pool.
- **Impermanent loss:** never more than zero without fees, for 2,000 random price moves, and equal to the textbook formula.
- **The client and the command** ([ledger_test.go](ledger_test.go), [cmd/ammlens/main_test.go](cmd/ammlens/main_test.go)): every command, and the server's errors, oversized answers, endless pages and a vote that expires, against a fake server.
- **The example** ([scripts/demo.sh](scripts/demo.sh)): every command on a standalone ledger, and a vote checked against the ledger.

CI runs all of it, with the race detector, and fails below 85% statement coverage of the library and the command.

The security analysis, with every tool's output, is in [docs/security-report.md](docs/security-report.md).

## Security considerations

- **Quotes are the ledger's arithmetic, not an estimate,** for the pool as it was in the last validated ledger. A trade sent later meets the pool as it is then, so set `SendMax` or `DeliverMin` as you would anyway.
- **Rounding favours the pool,** as xrpld's does, to within one part in 10^15 of a balance. `Number`'s division drops its remainder before it rounds, so on rare extreme pools a quote can favour the trader by less than that. That's the ledger's own behaviour, reproduced.
- **The server is trusted to report the pool.** Its answers are checked, bounded at 8 MiB and refused when they're about another pool or account, but a dishonest server can still misreport balances. Use a server you run or trust, over HTTPS when it isn't local.
- **Seeds stay local.** `XRPL_SEED` is read only from the environment, the vote is signed on this machine, and only the signed transaction goes to the server. Nothing else `ammlens` does signs or sends anything.
- **A vote's fee is capped.** The server suggests the transaction fee, so a vote pays at most 0.1 XRP, and fails rather than pay more. `Ledger.MaxFee` changes the cap.
- **Only `vote --send` changes the ledger,** and it's followed until it's validated, and checked against the prediction.
- **The local ledger's config is for tests only.** Its admin port accepts any address, which is safe only in a container published on `127.0.0.1`. `examples/market` uses admin signing, and refuses any server that isn't standalone.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **Single-asset deposits and withdrawals only.** Two-asset and LP-token-denominated ones, and bids for the auction slot, aren't quoted.
- **Direct swaps only:** one hop through the pool, with no order book offers competing. With offers in the book, or a payment of several hops, the ledger's payment engine may split a trade between them, and the quote no longer applies.
- **XRP and IOU tokens only.** Pools holding multi-purpose tokens aren't supported.
- **Mainnet's rules as of xrpld 3.4.1.** The arithmetic is that of the small `Number` scale, with fixAMMv1_1 and fixAMMv1_3. If SingleAssetVault or LendingProtocol is enabled, xrpld moves to a 19-digit `Number`, and quotes may then differ in the last digits.
- **A position's split into fees and impermanent loss** assumes its deposits were in the pool's proportions. The overall change against holding holds either way.
- **Not yet run on Testnet or Devnet.** The tests run on a local standalone ledger with Mainnet's amendments.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p105-xrpl-amm-analyzer`.

## License

[MIT](LICENSE)
