# P$T place accounts

Deploy only `Place(bytes32 individualsRoot_, bytes32 organisationsRoot_, address founder_)`. The constructor refuses a zero root (`InvalidRoot`) and a zero founder or the collection itself as founder (`InvalidAddress`), and calls no other contract. The collection inherits `PlaceAccounts` and creates one concrete `PlaceAccount` on each successful claim. The Sepolia rehearsal on chain 11155111 passes the singleton root `0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8` twice, followed by `$owner` (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`). The sole member of both trees and the royalty treasury is `0x4e0fA57Bde726079356537E2F34d671E9F41ADbc`. Its proof in either group is `[]`.

## Places

| Ids | Holder at deployment | How a place leaves |
| --- | --- | --- |
| 1 to 60 | the founder | transfer; never claimed |
| 61 to 1530 | the collection | `claimIndividual(bytes32[])` gives the caller `nextIndividualId` |
| 1531 to 3000 | the collection | `claimOrganisation(bytes32[])` gives the caller `nextOrganisationId` |

An address can claim once per group. A member of both trees can take one place from each. A proof admits its caller to a pool and reserves no particular place. Claims revert, in this order, with `ReentrantClaim`, `AlreadyClaimed`, `SoldOut` or `InvalidProof`. The views are `individualsRoot`, `organisationsRoot`, `founder`, `nextIndividualId`, `nextOrganisationId`, `claimedIndividual(address)`, `claimedOrganisation(address)`, `isIndividual(address,bytes32[])` and `isOrganisation(address,bytes32[])`. After a pool sells out its next id is one past its last place, 1531 or 3001.

`tokenURI(id)` is base64 JSON with no spaces and these keys in order: `id`, `chainId`, `collection`, `name` (`place #<id>`), `tile_id` (null), `holder_address` (the owner, null while the collection holds the place), `words` (null), `place_value` (1), `bound_key` (the claimant, or null). Addresses are lowercase hex. `receiptOf(id)` is the SHA-256 of those bytes. **It changes with every change of holder**, and returns to an earlier value if the place returns to that holder.

## Collection integration

Before a pool's place is claimed, `ownerOf(id)` is Place, `claimantOf(id)` and `ownershipEpoch(id)` are zero, and no wallet has been created. A founder place starts with owner `founder`, epoch one and no claimant, and its claimant stays zero. The mixin stores `claimantOf`; the host implements `ownerOf` and `ownershipEpoch`. A zero epoch means nobody holds the place yet, and no account can be created or controlled for it.

No account exists for a founder place at deployment. Its current owner, the founder or a buyer, creates it with `activateAccount(id)`, which returns the address. Anyone else gets `Unauthorized`, including an approved operator and any caller for an unclaimed place. An id outside 1 to 3000 gets `InvalidId`, and a place that already has its account gets `AccountAlreadyActive`. The claimant in `AccountActivated`, `activationClaimant()` and the provenance is then the zero address.

`accountOf(id)` predicts the CREATE2 address using Place as deployer. The salt is returned by `accountSalt(id)`. Hash the concatenation of the exact compiled PlaceAccount creation code and `abi.encode(accountDeploymentChainId, address(place), id, salt)` for the initcode hash. The immutable deployment chain keeps predictions stable across chain ID changes. Prediction alone proves neither valid inventory nor control. Use IDs 1 through 3000 and check `isAccountActive(id)` before sending assets. The predicted account of a pool place nobody has claimed has no code and no registry entry, so Place cannot tell it from an ordinary address and accepts it as a recipient. Nothing can move a place or other asset sent there until that pool place is claimed, and a pool whose members have all claimed never reaches the remaining ids. A claim on another chain ID reverts.

On claim, Place records the claimant once. Every move checks recipient ancestry before updating approvals, balances, owner and epoch. Claim increments the epoch to one, then activation rechecks ancestry, deploys the wallet and emits `AccountActivated`. Place emits `Claimed` before invoking the receiver. The receiver can use the wallet or transfer the seat onward, but cannot enter either claim. Rejection rolls back the entire claim including wallet creation and any onward transfer. Later transfers increment the epoch even for self-transfers. They leave the wallet address and original claimant intact.

An eligible member with code must return the ERC-721 receiver selector on claim. This includes an EOA delegating to code under EIP-7702. A rejected delivery leaves both the claim flag and the inventory available.

Place checks both parties' local seat ownership when applying a token approval or an operator grant. Transferring a seat invalidates grants from or to its account, including grants involving accounts controlled through that seat. A party is controlled through a seat when it is the seat's `accountOf` address or any other contract whose `token()` names that seat on this chain, such as a second `PlaceAccount` that somebody deployed for it. A wallet whose `token()` names another collection's token is followed to that token's current `ownerOf`. Its grants end when that holder changes and when a seat above the holder is transferred. Place keeps no history for other collections, so a foreign token that returns to an earlier holder restores the grants made under that holder. Read `getApproved` and `isApprovedForAll` after a transfer to see the effective permissions.

The check follows up to 32 controlling tokens per party and uses the cycle check's probes, each with a 50,000 gas cap. Deeper paths require unwinding before a fresh grant. A contract that gives no readable `token()` answer, names another chain or names no place of this collection is an ordinary address here, as is a wallet whose foreign collection gives no readable owner. A wallet that can change its own answer can end or restore only grants it is a party to. Other token contracts enforce their own approval rules, and a buyer should check those permissions separately.

## Public interfaces and compatibility

`PlaceAccount` implements the ERC-6551 account signatures `token()`, `state()`, and `isValidSigner(address,bytes)`, plus the ERC-6551 executable signature `execute(address,uint256,bytes,uint8)`. It supports ERC-165 discovery for those interfaces, ERC-1271, ERC-721 receiving, and ERC-1155 receiving. `execute` permits operation `0` (CALL) only. It can hold ETH, ERC-20, ERC-721, and ERC-1155 assets and pay arbitrary CALL targets. There is no delegatecall, upgrade proxy, arbitrary signer set, or external registry lookup. It is **ERC-6551-style**, not an account deployed by the canonical ERC-6551 registry; registry-based address derivation will give a different address.

`token()` returns the immutable `(tokenChainId, collection, tokenId)`. `binding()` returns `(tokenChainId, collection, tokenId, accountChainId, account, creator, implementation, salt, provenance)`. Here `creator` is Place itself, `implementation` is the concrete account itself, and there is no registry. The account also exposes `activationClaimant`, `activationOwner`, `activationEpoch`, and `activationBlock`. `provenance = keccak256(abi.encode("PST_PLACE_ACCOUNT_V1", tokenChainId, collection, tokenId, account, creator, activationClaimant, activationOwner, activationEpoch, activationBlock))`. The salt is `keccak256(abi.encode("PST_PLACE_ACCOUNT_V1", tokenChainId, collection, tokenId))`.

`control()` returns `(seatOwner, originalClaimant, epoch, available)`. It reports unavailable if either chain binding mismatches, the collection view reverts, or the owner or epoch is zero. `originalClaimant` is zero for a founder place, which does not make control unavailable. Only the current `ownerOf` seat controls execution or signatures. `claimantOf` is historical provenance and does not grant wallet authority. The separate personal identity or DID association must be implemented additively by a later component; transferring the seat does not transfer a person's identity. `owner()` returns zero when control is unavailable.

`state()` is `uint256(keccak256(abi.encode(currentEpoch, nonce)))`; it changes after an execution or ownership transition and is not a monotonic counter. The separate `nonce()` starts at zero and increments before each successful CALL. `isValidSigner(signer, context)` returns its selector only when `signer == current owner` and `context == abi.encode(current ownershipEpoch)`. Empty or stale context returns zero. This deliberate context rule prevents an old signer session from appearing current after a transfer away and back. A contract owner can authorize signatures via ERC-1271 and call `execute` directly.

## Signature format

The domain is EIP-712 `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)` with name `PST Place Account`, version `1`, live chain ID, and this account address. The account exposes `domainSeparator()`, `executionDigest(...)`, and `validationDigest(hash)` for clients. Sign the returned 32-byte digest directly; do not add an `eth_sign` prefix.

| Use | EIP-712 primary type and fields |
| --- | --- |
| Signed CALL | `Execution(uint256 tokenChainId,address tokenContract,uint256 tokenId,uint256 ownershipEpoch,uint256 nonce,address to,uint256 value,bytes32 dataHash,uint8 operation,uint256 deadline)`; `dataHash = keccak256(data)`, `operation = 0`, `nonce = account.nonce()`. Submit through `executeWithSignature(to,value,data,deadline,signature)`. |
| ERC-1271 | `Validation(uint256 tokenChainId,address tokenContract,uint256 tokenId,uint256 ownershipEpoch,bytes32 hash)`; pass the original `hash` and signature to `isValidSignature(hash,signature)`. |

The account accepts a 65-byte `r || s || v` signature with `v` 27 or 28 and low `s` if it recovers the current owner, including a delegated EOA. If that check fails and the owner has code, the account calls the owner's ERC-1271 `isValidSignature(digest,signature)` with a 50,000 gas cap. This also permits nested account owners: the inner owner's signature validates the outer account's typed digest. Every place account in the chain spends part of that one 50,000 gas allowance on its own control reads, so the chain is short. Two place accounts above the validating account fit: account, its owner account, that account's owner account, then a key. A third account owner returns `0xffffffff` whatever gas the caller supplies, and signed CALLs through it revert `InvalidSignature`. A holder behind a longer chain calls `execute` through each account instead. An invalid or unavailable owner returns ERC-1271 failure `0xffffffff`; a stale or expired signed CALL reverts. The execution nonce prevents state-change replay, and the ownership epoch prevents replay after transfer away and back. Any contract owner that needs more than 50,000 gas for ERC-1271 cannot authorize by signature through this module, though it may call `execute` directly.

A signed CALL binds no gas amount, and anyone may submit it. The account forwards the gas it is given and reverts, keeping the nonce, when the target call fails. A target that tolerates its own failed inner calls (a `try`/`catch`, an unchecked low-level call, a batch that allows failures) can still return normally with that work skipped when the submitter supplies little gas, and the nonce is then spent. Sign calls only for targets that revert when their work fails, or send such calls with `execute`.

## Events

`AccountActivated(uint256 indexed tokenId, address indexed account, address indexed claimant, uint256 tokenChainId, address collection, uint256 accountChainId, address creator, address implementation, bytes32 salt, bytes32 provenance, uint256 ownershipEpoch)` emits after the concrete account exists and before the ERC-721 receiver callback. The event and `binding()` carry the full binding descriptor. The account emits `FundsReceived(address indexed sender,uint256 amount)` for native ETH sent to `receive()`, and `CallExecuted(address indexed target,uint256 value,bytes32 indexed dataHash,uint256 indexed nonce,uint256 ownershipEpoch,bool bySignature,bytes32 returnHash)` after a successful CALL. Reverted calls leave no nonce or event change. The collection's own transfer and claim events remain the source of seat history.

## Cycle checks and limits

`_checkRecipient` rejects the predicted wallet address even before creation. For local accounts it walks the current owners and checks that each place is held. The first transfer of a founder place records its predicted account address, so the walk also sees founder accounts that have not been created yet and two of them cannot end up owning each other. For other contracts it probes `token()` and follows the reported collection's `ownerOf`. It rejects a path back to the moving token, including another wallet bound to that same token. It also rejects unavailable parents, wrong-chain descriptors and paths that fail to terminate within 32 iterations. Id zero is no place here, so a wallet bound to id zero of this collection is refused. Id zero of another collection is followed like any other id.

Foreign probes have a 50,000 gas cap each. An absent, reverting, wrong-length or malformed `token()` response looks like an ordinary recipient, and a malformed `ownerOf` reply counts as unreadable. Undeployed code, hidden or mutable foreign bindings and later changes in foreign ownership cannot be ruled out. A local account activated later must pass its own ancestry check. Keep these checks in the shared move path and at activation.

## Offline checks

Run `forge fmt --check`, `forge test --offline` and `forge build --offline --sizes`. Tests in `test/collection` use the actual Place contract. The harness in `test/accounts` additionally exercises disabled control, repeated activation and signature edge cases. Gas metering pauses only in the two sell-out tests, each of which makes 1,470 claims and one sold-out attempt.

The adapted Place runtime is 18,602 bytes. Creation code is 19,231 bytes, or 19,327 with the constructor arguments. PlaceAccount runtime is 7,017 bytes. See the [Sepolia deployment measurements](deploy.md).

The following per-call gas measurements are from the pre-adaptation build at `d3127e3`.

| Transaction | Gas |
| --- | --- |
| `claimIndividual` with an empty proof, account included | 1,666,165 |
| `claimOrganisation` with an empty proof, account included | 1,666,166 |
| `activateAccount` for a founder place | 1,512,342 |
| `transferFrom`, first move of a founder place | 132,703 |
| `transferFrom` afterwards, to a new holder | 76,283 to 78,311 |

The per-call measurements come from `forge test --isolate --gas-report`. Remeasure after changing the sources or compilation inputs. These are simulation results only.

`PlaceRecords` is not part of Place. As written it refuses a seat whose claimant is zero, so it would refuse founder places if it were inherited later.
