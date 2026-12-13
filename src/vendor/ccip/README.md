# CCIP's client interfaces, vendored

These three files are copied unmodified from Chainlink's
[chainlink-ccip](https://github.com/smartcontractkit/chainlink-ccip) repository, at commit
[`5504392e106ef7c57d93792d28446795bb29e241`](https://github.com/smartcontractkit/chainlink-ccip/tree/5504392e106ef7c57d93792d28446795bb29e241/chains/evm/contracts),
the head of `main` on 2026-12-11, under `chains/evm/contracts/`:

| File | SHA-256 |
|---|---|
| `libraries/Client.sol` | `9a8b02a4cf05f2a6a75287fb37f3a271404ccb477af0da001ac7b93835ad39cd` |
| `interfaces/IRouterClient.sol` | `05fc882e5af0dfc2840d99ed887b5c405cf555525cc8d1329787dac369dff1e3` |
| `interfaces/IAny2EVMMessageReceiver.sol` | `a2e161a2c241a5e0a1807bdf908d47eb8527f349bc2f56c6fbcc6bcf2c3ba4c2` |

Each is identical to the same file at CCIP's release tag
[`contracts-ccip-v2.0.0`](https://github.com/smartcontractkit/chainlink-ccip/tree/contracts-ccip-v2.0.0/chains/evm/contracts).

Each file is under the MIT license, as its SPDX header says, copyright SmartContract ChainLink Limited
SEZC. They're the CCIP v2.0.0 client library and interfaces an application uses to send and receive
messages. The rest of CCIP, its Router and ramps among them, is under the Business Source License 1.1,
and none of it is copied here: the tests' router in `test/mocks/MockRouter.sol` is written from
scratch, following the Router's behaviour as its source and CCIP's documentation describe it.
