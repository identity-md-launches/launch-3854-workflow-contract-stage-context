# Place contract-stage adaptation

The Sepolia factory deploys one application, `src/Place.sol:Place`, with zero ETH. Its existing nonpayable constructor takes the individuals root, the organisations root and `$owner`, in that order. Both roots are `0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8`. The founder receives IDs 1–60. Place holds the other 2,940 IDs in two claim pools. The constructor uses only its arguments and local state. Place creates each token-bound account later, on claim or founder-place activation. [Compiled ABI](docs/abi/Place.json)

## Imported findings

| Finding | Observation on the imported implementation | Change and regression coverage |
| --- | --- | --- |
| Medium · `ce9175cf2074` · Seat approvals | After a seat transfer, the approval getter still returned an active grant from its account. Authorization used the same stored grants without checking the seat epoch. | `src/Place.sol` binds both ERC-721 grant types to the move counters of registered local seats on the owner and spender sides. The getters, operator authority to approve, and transfer authorization check the same permissions. `src/accounts/PlaceAccounts.sol` shares its seat registry and existing depth bound with the collection. `test/collection/Wallet.t.sol` covers both directions, transfer away and back, renewed grants, predicted addresses, unrelated transfers and nested accounts. |
| Low · `32eaae9e3c24` · Delegated owner | A valid owner-key signature passed before installing an EIP-7702 delegation designator and failed afterward. Local wallet consent in the standalone records module also failed. | `src/accounts/PlaceAccount.sol` and `src/records/PlaceRecords.sol` use the existing low-s ECDSA check extracted into the internal library `src/accounts/OwnerSignature.sol`. Owners with code can use their own key or ERC-1271. Records still require a local chain for a wallet with local code. `test/accounts/PlaceAccounts.t.sol` covers validation and signed execution, and `test/records/PlaceRecords.t.sol` covers local consent and foreign-chain rejection. |
| Info · `bd50c04d7364` · Rehearsal founder | The Sepolia guard returned `WrongFounder` for the approved launch owner. | `script/Sepolia.s.sol` now rehearses both creation routes with founder `0x293a101C65A367263141E0F354f1c6fCD190CEf3`. The treasury, `0x4e0fA57Bde726079356537E2F34d671E9F41ADbc`, remains the sole member of both trees and the 2% royalty recipient. `test/deploy/Deploy.t.sol` verifies the two roles, both roots, both routes, all 3,000 initial owners and the treasury's two claims. |

The low-severity report also described the ERC-721 receiver check. A member with code must acknowledge safe delivery. This is the documented claim rule. `test/collection/Place.t.sol` verifies that rejection rolls back both pools and that the member can claim once it can receive the tokens.

Approval checks follow up to 32 controlling tokens per party. Deeper ownership chains can arise when an ancestor moves. Grants involving an unresolved chain become ineffective, and creating a fresh grant requires shortening it. Other collections govern the approvals recorded in their own contracts. The place account's bytecode changed, so clients predicting a new account address should use the released build or call `accountOf`.

## Revision after independent review

Each reported finding was run against the accepted tree before anything changed.

| Finding | Observation on the accepted tree | Change and regression coverage |
| --- | --- | --- |
| Medium · `b7f2224f668f` · Grants of a second wallet | Reproduced. The supplied proof failed both cases, and a token approval from the second wallet also survived the sale. The grant lineage found seats only through Place's own account registry, while the recipient check also follows any contract whose `token()` names a seat. | `src/Place.sol`: `_approvalLineage` now resolves each party and ancestor through the new `_controllingToken`, which uses the registry first and then the same capped `token()` probe as `_checkRecipient`. A seat of this collection is folded with its move counter exactly as before. A wallet of another collection's token is folded with that token and its current holder, then the walk continues from the holder, so a local seat above it also counts. Unreadable, wrong-chain and out-of-range replies leave the wallet an ordinary address. `src/accounts/PlaceAccounts.sol`: `_readToken` and `_readOwner` became `internal` so Place can share them. Both now treat a reply whose address word has high bits set as unreadable instead of reverting in the decoder, because the approval views call them and must not revert on a party's malformed answer. `test/collection/Wallet.t.sol`: `testSecondWalletGrantsEndWithSeat`, `testAccountBehindSecondWalletFollowsSeat`, `testForeignTokenWalletGrantsFollowItsHolder` and `testUnresolvedBindingsStayOrdinaryParties`. |
| Low · `cb2e1edd4b7d` · Foreign token id zero | Reproduced. A wallet bound to id zero of another collection was refused on claim and on transfer with `AccountControlUnavailable`. | `src/accounts/PlaceAccounts.sol`: `_checkRecipient` refuses id zero only for this collection. `testForeignTokenZeroWallet` covers the claim, both transfer forms and the local refusal. |
| Low · `a06e927bb7da` · Nested owner signatures | Reproduced. Two place accounts above an account validate, a third does not. The 50,000 gas allowance for the owner's ERC-1271 check is the project's documented design, and raising it changes what an owner contract can make a caller spend. | No contract change. `docs/accounts.md` states the limit and the `execute` route for longer chains. `testNestedOwnerSignatureLimit` passes at the limit, fails one past it and drives the innermost account by nested `execute`, also under `--isolate`. |
| Low · `9922b5e256ec` · Gas of a signed CALL | Reproduced with a target that catches its own failed inner call: at 175,000 gas the nonce was spent and the work skipped. The account itself forwards the gas it has and reverts when the target call fails. Binding a gas amount means a new field in the signed `Execution` type and a new `executeWithSignature` signature, which changes the wallet's published signing interface. | No contract change. `docs/accounts.md` states that a signed CALL binds no gas and which targets are safe to sign for. The interface change is left to the project's owner. |
| Info · `c38cd8a1782d` · Predicted pool accounts | Reproduced. A place moved to `accountOf(62)` before place 62 is claimed stays there. The address has no code and no registry entry, and recognising it would need a reverse lookup over 2,940 predicted addresses. | No contract change, as the report recommends. `docs/accounts.md` states the consequence beside the existing `isAccountActive(id)` advice. |

The approval views and operator transfers now make up to two capped static calls per controlling contract in a party's chain. Parties without code cost one extra code-size read. Place's ABI is unchanged, and PlaceAccount's bytecode and predicted addresses are unchanged by this revision.

## Launch compatibility and handoff

- `src/Place.sol` uses string concatenation for the exact JSON bytes consumed by `tokenURI` and `receiptOf`. `src/accounts/PlaceAccounts.sol` and `script/Sepolia.s.sol` use byte concatenation for creation code and encoded constructor words. These changes avoid packing multiple dynamic values together. The receipt, address-prediction and factory tests compare the results independently.
- `docs/abi/Place.json` contains the ABI array from the compiled application. `test/deploy/export.test.mjs` compares the delivered array with the compiler artifact.
- `README.md`, `docs/accounts.md` and `docs/deploy.md` identify the approved founder and the role of the treasury. The README describes claim simulation for the release check. The account guide and `docs/records.md` document the signature rules, and the account guide describes approval expiry and receiver requirements. `docs/mainnet.md` points to the refreshed deployment measurements.

## Local verification

| Check | Result |
| --- | --- |
| `forge build` | Passed with the repository's solc 0.8.26 configuration. Foundry emitted lint warnings. |
| `forge test` | 78 passed, 0 failed, 0 skipped. The four fuzz tests each ran 256 cases with seed `0x4201c65d7daf86c243f07d082d6400e06899271e02301d41e435ed82db841fd8`. |
| Node suites under `test/` and `tools/tree/` | 241 passed with `PST_REQUIRE_COMPILED=1`, including comparison of the exported ABI with the artifact and the compiled-Place checks. |
| Sepolia rehearsal | The local CREATE2 trace contained the reviewed creation code, both roots and the approved founder. Init code including arguments was 19,327 bytes. Runtime was 18,602 bytes. The reachable-opcode check on that runtime passed. Estimated deployment gas was 4,183,040 through the rehearsal factory and 4,171,585 directly. |

These results cover the source contribution. Independent review, manifest verification and live deployment belong to subsequent stages.
