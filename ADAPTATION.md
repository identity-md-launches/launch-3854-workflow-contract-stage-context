# Place contract-stage adaptation

The Sepolia factory deploys one application, `src/Place.sol:Place`, with zero ETH. Its existing nonpayable constructor takes the individuals root, the organisations root and `$owner`, in that order. Both roots are `0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8`. The founder receives IDs 1–60. Place holds the other 2,940 IDs in two claim pools. The constructor uses only its arguments and local state. Place creates each token-bound account later, on claim or founder-place activation. [Compiled ABI](docs/abi/Place.json)

## Imported findings

| Finding | Observation on the imported implementation | Change and regression coverage |
| --- | --- | --- |
| Medium · `ce9175cf2074` · Seat approvals | After a seat transfer, the approval getter still returned an active grant from its account. Authorization used the same stored grants without checking the seat epoch. | `src/Place.sol` binds both ERC-721 grant types to the move counters of registered local seats on the owner and spender sides. The getters, operator authority to approve, and transfer authorization check the same permissions. `src/accounts/PlaceAccounts.sol` shares its seat registry and existing depth bound with the collection. `test/collection/Wallet.t.sol` covers both directions, transfer away and back, renewed grants, predicted addresses, unrelated transfers and nested accounts. |
| Low · `32eaae9e3c24` · Delegated owner | A valid owner-key signature passed before installing an EIP-7702 delegation designator and failed afterward. Local wallet consent in the standalone records module also failed. | `src/accounts/PlaceAccount.sol` and `src/records/PlaceRecords.sol` use the existing low-s ECDSA check extracted into the internal library `src/accounts/OwnerSignature.sol`. Owners with code can use their own key or ERC-1271. Records still require a local chain for a wallet with local code. `test/accounts/PlaceAccounts.t.sol` covers validation and signed execution, and `test/records/PlaceRecords.t.sol` covers local consent and foreign-chain rejection. |
| Info · `bd50c04d7364` · Rehearsal founder | The Sepolia guard returned `WrongFounder` for the approved launch owner. | `script/Sepolia.s.sol` now rehearses both creation routes with founder `0x293a101C65A367263141E0F354f1c6fCD190CEf3`. The treasury, `0x4e0fA57Bde726079356537E2F34d671E9F41ADbc`, remains the sole member of both trees and the 2% royalty recipient. `test/deploy/Deploy.t.sol` verifies the two roles, both roots, both routes, all 3,000 initial owners and the treasury's two claims. |

The low-severity report also described the ERC-721 receiver check. A member with code must acknowledge safe delivery. This is the documented claim rule. `test/collection/Place.t.sol` verifies that rejection rolls back both pools and that the member can claim once it can receive the tokens.

Approval checks follow up to 32 registered local accounts per party. Deeper ownership chains can arise when an ancestor moves. Grants involving an unresolved chain become ineffective, and creating a fresh grant requires shortening it. Other collections and foreign wallets govern their own permissions. The place account's bytecode changed, so clients predicting a new account address should use the released build or call `accountOf`.

## Launch compatibility and handoff

- `src/Place.sol` uses string concatenation for the exact JSON bytes consumed by `tokenURI` and `receiptOf`. `src/accounts/PlaceAccounts.sol` and `script/Sepolia.s.sol` use byte concatenation for creation code and encoded constructor words. These changes avoid packing multiple dynamic values together. The receipt, address-prediction and factory tests compare the results independently.
- `docs/abi/Place.json` contains the ABI array from the compiled application. `test/deploy/export.test.mjs` compares the delivered array with the compiler artifact.
- `README.md`, `docs/accounts.md` and `docs/deploy.md` identify the approved founder and the role of the treasury. The README describes claim simulation for the release check. The account guide and `docs/records.md` document the signature rules, and the account guide describes approval expiry and receiver requirements. `docs/mainnet.md` points to the refreshed deployment measurements.

## Local verification

| Check | Result |
| --- | --- |
| `forge build` | Passed with the repository's solc 0.8.26 configuration. Foundry emitted lint warnings. |
| `forge test` | 72 passed, 0 failed, 0 skipped. The four fuzz tests each ran 256 cases with seed `0x4201c65d7daf86c243f07d082d6400e06899271e02301d41e435ed82db841fd8`. |
| Node tree, proof-vector and deployment-export suites | 30 passed, including comparison of the exported ABI with the artifact. |
| Node compiled-Place verification suite | 7 passed against the locally built contract. |
| Sepolia rehearsal | The local CREATE2 trace contained the reviewed creation code, both roots and the approved founder. Init code including arguments was 18,995 bytes. Runtime was 18,270 bytes. The reachable-opcode check on that runtime passed. Estimated deployment gas was 4,110,891 through the rehearsal factory and 4,099,582 directly. |

These results cover the source contribution. Independent review, manifest verification and live deployment belong to subsequent stages.
