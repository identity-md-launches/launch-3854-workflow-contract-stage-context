# Place contract properties

These tests exercise the accepted `Place` implementation and its deployed `PlaceAccount`
wallets. They require no RPC, deployment, environment secrets, FFI, or external packages.
`../vendor/forge-std` contains the ordinary source files and licenses of forge-std v1.9.7;
relative imports avoid changes to the project's configuration or remappings.

| Suite | Checks |
| --- | --- |
| `PlaceInventory.invariant.t.sol` | Independent ownership/balance/approval model, separate overlapping eligibility groups, claim replay, invalid proofs and recipients, unsafe receiver rollback, activation, immutable claimants, account control and epochs |
| `PlaceAccountCustody.invariant.t.sol` | ETH, ERC-20 and ERC-721 conservation; deposits and full withdrawals; changing seat owners; signed instructions submitted before/after nonce, ownership and time changes; failed calls, wrong-chain execution and unsupported operations |
| `PlaceWalletGas.t.sol` | Supplied minimum-successful-gas helper on both claims, founder activation, transfer and both safe-transfer overloads, direct execution and signed execution; EOA/contract recipients, foreign account probes and ERC-1271 owner validation |
| `PlaceGrantLineage.invariant.t.sol` | Token and operator grants of nine parties (people, registered accounts, second wallets, an uncreated account, a foreign token's wallet) last exactly as long as control of both parties, over random seat moves, foreign transfers, activation, grants and uses; ownership loops are refused |
| `PlaceGrantGas.t.sol` | Grants and operator transfers whose parties are found through capped probes, at a wallet's gas: same result and events, and the stored grant works. Ended grants stay unusable at every sampled gas limit, with probes that spend almost the whole cap. Unresolvable wallets and accounts below a foreign wallet |
| `PlaceAtomicity.t.sol` | Rejected claim callback rolls back account creation and spending of prefunded ETH; failed signed CALL refunds attached ETH and permits retry; reentrant execution and replay fail; self-transfers invalidate approval/context; nonpayable entry points reject value; wrong-chain claim rolls back |
| `PlaceMetadata.t.sol` | Independent Foundry encoding oracles, decoded tokenURI JSON against receiptOf, parsed coordinates and holder/claimant fields, all pool boundaries, receipt round trips and binary/base64 padding edges |

## Stateful campaign

The inventory and custody handlers use 256 runs of 64 random calls, the grant handler 128. Expected errors are caught and checked
against their selectors (inventory, grants) or full revert bytes (custody). Any unexpected result
sets a persistent `modelViolation` flag checked by an invariant; it cannot disappear as
an ignored handler revert. Setup deliberately exercises successful and rejected calls,
with unit assertions that those paths ran. Only the explicitly listed handler methods
are fuzz targets. Inputs are bounded without discarded `vm.assume` runs.

The inventory model has eight EOAs. Four are individual members, four are organisation
members, and two overlap. It models all 60 founder IDs and all eight claimable IDs for
these trees. The remaining inventory cannot be claimed by these actors. Existing
`test/collection/Place.t.sol` separately checks ownership of every ID and exhausts
both 1,470-token pools. Inventory transitions never assign tokens to untracked holders.

The custody model uses four EOAs, one actual founder account, a fixed-supply ERC-20
fixture, and a second Place NFT. No assets are minted or injected with `deal` during
random sequences. It tracks intended deposits, successful payments and execution counts
independently of the wallet's balance and nonce. ETH and tokens are conserved across
the account and all actors. The actual Place NFT balances are checked too.

The property selection follows the five supplied discovery categories: conservation
(balances/supply), transitions (claims/epochs/nonces), round trips (receipts and self
transfers), authority/liveness (withdrawals and rejection rollback), and token-specific
properties (ownership, approval clearing and receiver behavior). The random inventory
model deliberately uses EOA holders. Nested holders belong to the grant model, which
stamps every wallet below a moved seat with a clock and never recomputes Place's hashes.
The nine parties cover chains of a few seats; the 32-token limit has its own unit test in
`test/collection/Wallet.t.sol`.

The wallet-gas helper is copied from the supplied reference with only its import path
changed. It checks all state-changing entry points in the deployed application that
reach capped probes or caught calls, comparing return bytes and events at the least
successful gas limit with ample gas. It restores state between attempts. Return data and
events do not show whether a stored grant works, so `PlaceGrantGas.t.sol` also reads the
state after a call at that limit. No gas skipping is asserted as successful behavior.
A signed CALL to a target that hides its own failed inner calls is the limit described in
`docs/accounts.md`; these suites do not assert that outcome.

## Reproduce offline

Run from the repository root. Build products are kept in the disposable scratch path.

```sh
FOUNDRY_OUT=test/scratch/out FOUNDRY_CACHE_PATH=test/scratch/cache forge build --offline
FOUNDRY_OUT=test/scratch/out FOUNDRY_CACHE_PATH=test/scratch/cache FOUNDRY_FUZZ_SEED=0x4201c65d7daf86c243f07d082d6400e06899271e02301d41e435ed82db841fd8 forge test --offline
```

New stateless fuzz tests run 1,000 cases each. The metadata chain ID input uses the
`uint64` range supported by Foundry; the independent decimal oracle checks the entire
`uint256` range. All fixtures are local. These checks do not attest a live deployment or
perform the independent launch review.

Validation with Foundry 1.8.3 and Solidity 0.8.26: offline build passed; the full offline
suite passed with the seed above (116 tests, zero failures, zero skips). The inventory and
custody campaigns made 16,384 calls each and the grant campaign 8,192, with zero handler
reverts or discards. Against the contracts as they were before the second-wallet grant fix
(`95ec8b8`), the grant campaign fails. No implementation defect was reproduced by these
checks on the current contracts.
