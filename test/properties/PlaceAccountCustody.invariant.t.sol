// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "../vendor/forge-std/src/Test.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount, IERC6551PlaceAccount} from "../../src/accounts/PlaceAccount.sol";

/// @dev A fixed-supply ERC-20 fixture. No minting during random sequences.
contract CustodyToken {
    mapping(address => uint256) public balanceOf;
    uint256 public constant totalSupply = 4000 ether;
    event Transfer(address indexed from, address indexed to, uint256 amount);

    constructor(address[4] memory actors) {
        for (uint256 i; i < 4; ++i) {
            balanceOf[actors[i]] = 1000 ether;
        }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }
}

contract CustodyRejectingTarget {
    error DeliberateFailure();

    receive() external payable {
        revert DeliberateFailure();
    }
}

contract PlaceAccountCustodyHandler is Test {
    address[4] public actors;
    Place public immutable place;
    PlaceAccount public immutable wallet;
    CustodyToken public immutable token;
    CustodyRejectingTarget public immutable rejecting;
    uint256 public ownerIndex;
    uint256 public modelEpoch = 1;
    address public modelAssetOwner;
    uint256 public ethDeposited;
    uint256 public ethPaid;
    uint256 public tokensDeposited;
    uint256 public tokensPaid;
    uint256 public executions;
    uint256 public rejectedCalls;
    bool public modelViolation;

    bytes private pendingSignature;
    uint256 private pendingAmount;
    uint256 private pendingDeadline;
    uint256 private pendingEpoch;
    uint256 private pendingNonce;

    constructor() {
        // Local fixture keys only; no account credentials or environment are used.
        for (uint256 i; i < 4; ++i) {
            actors[i] = vm.addr(101 + i);
        }
        bytes32 root = keccak256(abi.encodePacked(actors[0]));
        place = new Place(root, root, actors[0]);
        vm.prank(actors[0]);
        wallet = PlaceAccount(payable(place.activateAccount(1)));
        token = new CustodyToken(actors);
        rejecting = new CustodyRejectingTarget();
        modelAssetOwner = actors[0];
    }

    function expectedETH() public view returns (uint256) {
        return ethDeposited - ethPaid;
    }

    function expectedTokens() public view returns (uint256) {
        return tokensDeposited - tokensPaid;
    }

    function _invoke(address caller, address target, uint256 value, bytes memory data, bytes memory expectedError)
        private
        returns (bool matched)
    {
        vm.prank(caller);
        (bool ok, bytes memory result) = target.call{value: value}(data);
        matched = expectedError.length == 0 ? ok : !ok && keccak256(result) == keccak256(expectedError);
        if (!matched) modelViolation = true;
        else if (!ok) ++rejectedCalls;
    }

    function _execute(address target, uint256 value, bytes memory data, uint256 attached) private returns (bool) {
        return _invoke(
            actors[ownerIndex],
            address(wallet),
            attached,
            abi.encodeCall(PlaceAccount.execute, (target, value, data, uint8(0))),
            ""
        );
    }

    function depositETH(uint256 actorSeed, uint256 amountSeed) external {
        address actor = actors[bound(actorSeed, 0, 3)];
        uint256 amount = bound(amountSeed, 0, actor.balance < 2 ether ? actor.balance : 2 ether);
        if (_invoke(actor, address(wallet), amount, "", "")) ethDeposited += amount;
    }

    function payETH(uint256 recipientSeed, uint256 amountSeed, uint256 attachedSeed, bool fullBalance) external {
        address recipient = actors[bound(recipientSeed, 0, 3)];
        address owner = actors[ownerIndex];
        uint256 attached = bound(attachedSeed, 0, owner.balance < 1 ether ? owner.balance : 1 ether);
        uint256 available = expectedETH() + attached;
        uint256 amount = fullBalance ? available : bound(amountSeed, 0, available);
        if (_execute(recipient, amount, "", attached)) {
            ethDeposited += attached;
            ethPaid += amount;
            ++executions;
        }
    }

    function changeSeat(uint256 recipientSeed) external {
        uint256 next = bound(recipientSeed, 0, 3);
        if (_invoke(
                actors[ownerIndex],
                address(place),
                0,
                abi.encodeCall(Place.transferFrom, (actors[ownerIndex], actors[next], 1)),
                ""
            )) {
            ownerIndex = next;
            ++modelEpoch;
        }
    }

    function unauthorizedExecution(uint256 callerSeed) external {
        uint256 caller = (ownerIndex + 1 + bound(callerSeed, 0, 2)) % 4;
        _invoke(
            actors[caller],
            address(wallet),
            0,
            abi.encodeCall(PlaceAccount.execute, (actors[caller], expectedETH(), bytes(""), uint8(0))),
            abi.encodeWithSelector(PlaceAccount.NotCurrentOwner.selector)
        );
    }

    function failedExecution(uint256 amountSeed, uint8 kind) external {
        address target = kind % 3 == 0 ? address(rejecting) : actors[3];
        uint256 amount = kind % 3 == 1 ? expectedETH() + 1 : bound(amountSeed, 0, expectedETH());
        uint8 operation = kind % 3 == 2 ? uint8(bound(kind, 1, 255)) : 0;
        bytes memory error = kind % 3 == 2
            ? abi.encodeWithSelector(PlaceAccount.UnsupportedOperation.selector)
            : abi.encodeWithSelector(
                PlaceAccount.CallFailed.selector,
                kind % 3 == 0 ? abi.encodeWithSelector(CustodyRejectingTarget.DeliberateFailure.selector) : bytes("")
            );
        _invoke(
            actors[ownerIndex],
            address(wallet),
            0,
            abi.encodeCall(PlaceAccount.execute, (target, amount, bytes(""), operation)),
            error
        );
    }

    function depositTokens(uint256 actorSeed, uint256 amountSeed) external {
        address actor = actors[bound(actorSeed, 0, 3)];
        uint256 amount = bound(amountSeed, 0, token.balanceOf(actor));
        if (_invoke(actor, address(token), 0, abi.encodeCall(CustodyToken.transfer, (address(wallet), amount)), "")) {
            tokensDeposited += amount;
        }
    }

    function payTokens(uint256 recipientSeed, uint256 amountSeed, bool fullBalance) external {
        uint256 amount = fullBalance ? expectedTokens() : bound(amountSeed, 0, expectedTokens());
        address recipient = actors[bound(recipientSeed, 0, 3)];
        if (_execute(address(token), 0, abi.encodeCall(CustodyToken.transfer, (recipient, amount)), 0)) {
            tokensPaid += amount;
            ++executions;
        }
    }

    function moveHeldNFT(uint256 recipientSeed) external {
        uint256 next = bound(recipientSeed, 0, 4);
        address recipient = next == 4 ? address(wallet) : actors[next];
        bytes memory data =
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", modelAssetOwner, recipient, 2);
        bool ok;
        if (modelAssetOwner == address(wallet)) {
            ok = _execute(address(place), 0, data, 0);
            if (ok) ++executions;
        } else {
            ok = _invoke(modelAssetOwner, address(place), 0, data, "");
        }
        if (ok) modelAssetOwner = recipient;
    }

    function wrongChainExecution() external {
        uint256 chain = block.chainid;
        vm.chainId(chain + 1);
        _invoke(
            actors[ownerIndex],
            address(wallet),
            0,
            abi.encodeCall(PlaceAccount.execute, (actors[3], uint256(0), bytes(""), uint8(0))),
            abi.encodeWithSelector(PlaceAccount.ControlUnavailable.selector)
        );
        vm.chainId(chain);
    }

    function prepareAuthorization(uint256 amountSeed, uint256 lifetimeSeed) public {
        pendingAmount = bound(amountSeed, 0, expectedETH());
        pendingDeadline = block.timestamp + bound(lifetimeSeed, 0, 1 days);
        pendingEpoch = modelEpoch;
        pendingNonce = executions;
        bytes32 digest = wallet.executionDigest(actors[3], pendingAmount, "", pendingDeadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(101 + ownerIndex, digest);
        pendingSignature = abi.encodePacked(r, s, v);
    }

    function submitAuthorization() external {
        if (pendingSignature.length == 0) prepareAuthorization(0, 0);
        bytes memory error;
        if (block.timestamp > pendingDeadline) {
            error = abi.encodeWithSelector(PlaceAccount.SignatureExpired.selector);
        } else if (pendingEpoch != modelEpoch || pendingNonce != executions) {
            error = abi.encodeWithSelector(PlaceAccount.InvalidSignature.selector);
        } else if (pendingAmount > expectedETH()) {
            error = abi.encodeWithSelector(PlaceAccount.CallFailed.selector, bytes(""));
        }
        bool matched = _invoke(
            actors[2],
            address(wallet),
            0,
            abi.encodeCall(
                PlaceAccount.executeWithSignature,
                (actors[3], pendingAmount, bytes(""), pendingDeadline, pendingSignature)
            ),
            error
        );
        if (matched && error.length == 0) {
            ethPaid += pendingAmount;
            ++executions;
        }
    }

    function advanceTime(uint256 elapsed) external {
        vm.warp(block.timestamp + bound(elapsed, 0, 1 days));
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract PlaceAccountCustodyInvariantTest is Test {
    PlaceAccountCustodyHandler private handler;
    Place private place;
    PlaceAccount private wallet;
    CustodyToken private token;

    function setUp() public {
        vm.chainId(11155111);
        handler = new PlaceAccountCustodyHandler();
        place = handler.place();
        wallet = handler.wallet();
        token = handler.token();
        for (uint256 i; i < 4; ++i) {
            vm.deal(handler.actors(i), 100 ether);
        }
        handler.depositETH(0, 1 ether);
        handler.depositTokens(0, 100 ether);
        handler.moveHeldNFT(4);
        handler.prepareAuthorization(1, 0);
        handler.submitAuthorization(); // Equality at the deadline must succeed.
        handler.submitAuthorization(); // Same signed instruction must not execute twice.
        handler.changeSeat(1);
        handler.unauthorizedExecution(0);
        bytes4[] memory selectors = new bytes4[](12);
        selectors[0] = handler.depositETH.selector;
        selectors[1] = handler.payETH.selector;
        selectors[2] = handler.changeSeat.selector;
        selectors[3] = handler.unauthorizedExecution.selector;
        selectors[4] = handler.failedExecution.selector;
        selectors[5] = handler.depositTokens.selector;
        selectors[6] = handler.payTokens.selector;
        selectors[7] = handler.moveHeldNFT.selector;
        selectors[8] = handler.wrongChainExecution.selector;
        selectors[9] = handler.prepareAuthorization.selector;
        selectors[10] = handler.submitAuthorization.selector;
        selectors[11] = handler.advanceTime.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector(address(handler), selectors));
    }

    function invariant_ETHAndTokensEqualDepositsLessSuccessfulPayments() public view {
        assertFalse(handler.modelViolation(), "unexpected outcome or wrong revert data");
        assertEq(address(wallet).balance + handler.ethPaid(), handler.ethDeposited(), "ETH accounting");
        assertEq(token.balanceOf(address(wallet)) + handler.tokensPaid(), handler.tokensDeposited(), "token accounting");
        uint256 ethTotal = address(wallet).balance;
        uint256 tokenTotal = token.balanceOf(address(wallet));
        for (uint256 i; i < 4; ++i) {
            ethTotal += handler.actors(i).balance;
            tokenTotal += token.balanceOf(handler.actors(i));
        }
        assertEq(ethTotal, 400 ether, "ETH created or lost");
        assertEq(tokenTotal, token.totalSupply(), "tokens created or lost");
        assertEq(address(handler.rejecting()).balance, 0);
    }

    function invariant_onlyCurrentSeatControlsAccountAndFailedCallsPreserveNonce() public view {
        address current = handler.actors(handler.ownerIndex());
        assertEq(wallet.owner(), current);
        assertEq(place.ownerOf(1), current);
        assertEq(wallet.nonce(), handler.executions(), "nonce changed without successful execution");
        assertEq(place.ownershipEpoch(1), handler.modelEpoch());
        assertEq(wallet.activationOwner(), handler.actors(0), "activation provenance mutated");
        assertEq(wallet.activationEpoch(), 1);
        assertEq(wallet.activationClaimant(), address(0));
        assertEq(place.claimantOf(1), address(0));
        for (uint256 i; i < 4; ++i) {
            bytes4 expected = i == handler.ownerIndex() ? IERC6551PlaceAccount.isValidSigner.selector : bytes4(0);
            assertEq(wallet.isValidSigner(handler.actors(i), abi.encode(handler.modelEpoch())), expected);
        }
        assertEq(wallet.isValidSigner(current, abi.encode(handler.modelEpoch() - 1)), bytes4(0));
    }

    function invariant_NFTCustodyFollowsExecutionsAndNeverMintsOrBurns() public view {
        address assetOwner = handler.modelAssetOwner();
        assertEq(place.ownerOf(2), assetOwner);
        uint256 walletTokens = assetOwner == address(wallet) ? 1 : 0;
        assertEq(place.balanceOf(address(wallet)), walletTokens);
        uint256 total = walletTokens + place.balanceOf(address(place));
        for (uint256 i; i < 4; ++i) {
            address actor = handler.actors(i);
            uint256 expected = (i == 0 ? 58 : 0) + (i == handler.ownerIndex() ? 1 : 0) + (assetOwner == actor ? 1 : 0);
            assertEq(place.balanceOf(actor), expected);
            total += expected;
        }
        assertEq(total, 3000);
        assertEq(place.balanceOf(address(place)), 2940);
        assertEq(place.totalSupply(), 3000);
    }

    function test_handlerStartsWithCustodySuccessfulPaymentAndRejectedReplay() public view {
        assertFalse(handler.modelViolation());
        assertEq(handler.executions(), 1);
        assertEq(handler.rejectedCalls(), 2);
        assertEq(address(wallet).balance, 1 ether - 1);
        assertEq(token.balanceOf(address(wallet)), 100 ether);
        assertEq(place.ownerOf(2), address(wallet));
    }
}
