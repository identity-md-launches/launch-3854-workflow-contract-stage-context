// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "../vendor/forge-std/src/Test.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount, IERC6551PlaceAccount} from "../../src/accounts/PlaceAccount.sol";
import {PlaceAccounts} from "../../src/accounts/PlaceAccounts.sol";

contract PrefundedClaimReceiver {
    Place public place;
    address public payee;
    bool public accepts;

    function configure(Place place_, address payee_, bool accepts_) external {
        place = place_;
        payee = payee_;
        accepts = accepts_;
    }

    function claim(bool organisation) external returns (uint256) {
        return organisation ? place.claimOrganisation(new bytes32[](0)) : place.claimIndividual(new bytes32[](0));
    }

    function onERC721Received(address, address, uint256 id, bytes calldata) external returns (bytes4) {
        PlaceAccount wallet = PlaceAccount(payable(place.accountOf(id)));
        wallet.execute(payee, address(wallet).balance, "", 0);
        return accepts ? this.onERC721Received.selector : bytes4(0);
    }
}

contract RetryableCallTarget {
    error TargetRejected();
    bool public rejects = true;
    uint256 public calls;
    event Echoed(bytes payload, uint256 value);

    function setRejects(bool value) external {
        rejects = value;
    }

    function echo(bytes calldata payload) external payable returns (bytes memory) {
        if (rejects) revert TargetRejected();
        ++calls;
        emit Echoed(payload, msg.value);
        return payload;
    }
}

contract ExecutionReentryTarget {
    PlaceAccount public wallet;
    bytes public replay;
    bool public directSucceeded;
    bool public replaySucceeded;
    bytes public directReason;
    bytes public replayReason;

    function configure(PlaceAccount wallet_, bytes calldata replay_) external {
        wallet = wallet_;
        replay = replay_;
    }

    receive() external payable {
        (directSucceeded, directReason) = address(wallet)
            .call(abi.encodeCall(PlaceAccount.execute, (address(this), address(wallet).balance, bytes(""), uint8(0))));
        (replaySucceeded, replayReason) = address(wallet).call(replay);
    }
}

/// forge-config: default.fuzz.runs = 1000
contract PlaceAtomicityTest is Test {
    Place private place;
    address private founder;
    address private member;
    address private payee;
    uint256 private constant MEMBER_KEY = 0xABCDE;

    function setUp() public {
        vm.chainId(11155111);
        founder = makeAddr("atomicity founder");
        member = vm.addr(MEMBER_KEY);
        payee = makeAddr("atomicity payee");
        bytes32 root = keccak256(abi.encodePacked(member));
        place = new Place(root, root, founder);
    }

    function _claimedAccount() private returns (PlaceAccount wallet) {
        vm.prank(member);
        place.claimIndividual(new bytes32[](0));
        wallet = PlaceAccount(payable(place.accountOf(61)));
    }

    function _sign(bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(MEMBER_KEY, digest);
        return abi.encodePacked(r, s, v);
    }

    function test_rejectedIndividualCallbackRollsBackPrefundedWalletAndPayment() public {
        _rejectedClaim(false);
    }

    function test_rejectedOrganisationCallbackRollsBackPrefundedWalletAndPayment() public {
        _rejectedClaim(true);
    }

    function _rejectedClaim(bool organisation) private {
        PrefundedClaimReceiver receiver = new PrefundedClaimReceiver();
        bytes32 root = keccak256(abi.encodePacked(address(receiver)));
        Place collection = new Place(root, root, founder);
        uint256 id = organisation ? 1531 : 61;
        address predicted = collection.accountOf(id);
        receiver.configure(collection, payee, false);
        vm.deal(address(this), 1 ether);
        (bool funded,) = predicted.call{value: 1 ether}("");
        assertTrue(funded);
        vm.expectRevert(Place.UnsafeReceiver.selector);
        receiver.claim(organisation);
        assertEq(predicted.balance, 1 ether, "prefunding lost on reverted creation");
        assertEq(predicted.code.length, 0, "rejected claim left an account deployed");
        assertEq(payee.balance, 0, "callback payment escaped rollback");
        assertEq(collection.ownerOf(id), address(collection));
        assertEq(collection.claimantOf(id), address(0));
        assertEq(collection.ownershipEpoch(id), 0);
        assertEq(collection.nextIndividualId(), 61);
        assertEq(collection.nextOrganisationId(), 1531);
        assertFalse(collection.claimedIndividual(address(receiver)));
        assertFalse(collection.claimedOrganisation(address(receiver)));
        assertEq(collection.balanceOf(address(collection)), 2940);

        receiver.configure(collection, payee, true);
        assertEq(receiver.claim(organisation), id, "failed attempt consumed eligibility");
        assertEq(collection.accountOf(id), predicted);
        assertTrue(collection.isAccountActive(id));
        assertEq(predicted.balance, 0);
        assertEq(payee.balance, 1 ether);
        assertEq(PlaceAccount(payable(predicted)).nonce(), 1);
        assertEq(PlaceAccount(payable(predicted)).owner(), address(receiver));
        assertEq(collection.balanceOf(address(collection)), 2939);
    }

    function testFuzz_failedSignedExecutionIsAtomicAndRetryable(bytes memory payload, uint96 amountSeed) public {
        PlaceAccount wallet = _claimedAccount();
        RetryableCallTarget target = new RetryableCallTarget();
        uint256 amount = bound(amountSeed, 0, 10 ether);
        vm.deal(address(this), amount);
        bytes memory callData = abi.encodeCall(RetryableCallTarget.echo, (payload));
        uint256 deadline = block.timestamp;
        bytes memory signature = _sign(wallet.executionDigest(address(target), amount, callData, deadline));
        uint256 beforeState = wallet.state();
        vm.expectRevert(
            abi.encodeWithSelector(
                PlaceAccount.CallFailed.selector, abi.encodeWithSelector(RetryableCallTarget.TargetRejected.selector)
            )
        );
        wallet.executeWithSignature{value: amount}(address(target), amount, callData, deadline, signature);
        assertEq(wallet.nonce(), 0);
        assertEq(wallet.state(), beforeState);
        assertEq(address(wallet).balance, 0);
        assertEq(address(this).balance, amount, "attached payment not refunded");
        assertEq(address(target).balance, 0);
        assertEq(target.calls(), 0);

        target.setRejects(false);
        bytes memory returned =
            wallet.executeWithSignature{value: amount}(address(target), amount, callData, deadline, signature);
        assertEq(abi.decode(returned, (bytes)), payload, "return bytes changed");
        assertEq(wallet.nonce(), 1);
        assertEq(target.calls(), 1);
        assertEq(address(target).balance, amount);
        vm.expectRevert(PlaceAccount.InvalidSignature.selector);
        wallet.executeWithSignature(address(target), amount, callData, deadline, signature);
        assertEq(wallet.nonce(), 1);
    }

    function test_reentrantTargetCannotExecuteAsOwnerOrReplayLiveSignature() public {
        PlaceAccount wallet = _claimedAccount();
        ExecutionReentryTarget target = new ExecutionReentryTarget();
        vm.deal(address(wallet), 2 ether);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory signature = _sign(wallet.executionDigest(address(target), 1 ether, "", deadline));
        bytes memory replay = abi.encodeCall(
            PlaceAccount.executeWithSignature, (address(target), 1 ether, bytes(""), deadline, signature)
        );
        target.configure(wallet, replay);
        wallet.executeWithSignature(address(target), 1 ether, "", deadline, signature);
        assertFalse(target.directSucceeded());
        assertEq(target.directReason(), abi.encodeWithSelector(PlaceAccount.NotCurrentOwner.selector));
        assertFalse(target.replaySucceeded());
        assertEq(target.replayReason(), abi.encodeWithSelector(PlaceAccount.InvalidSignature.selector));
        assertEq(wallet.nonce(), 1);
        assertEq(address(wallet).balance, 1 ether);
        assertEq(address(target).balance, 1 ether);
    }

    function testFuzz_selfTransferRevokesTokenApprovalAndSignerContext(uint8 idSeed, uint8 repeatsSeed) public {
        uint256 id = bound(idSeed, 1, 60);
        uint256 repeats = bound(repeatsSeed, 1, 16);
        vm.prank(founder);
        PlaceAccount wallet = PlaceAccount(payable(place.activateAccount(id)));
        bytes32 receipt = place.receiptOf(id);
        for (uint256 i; i < repeats; ++i) {
            uint256 epoch = place.ownershipEpoch(id);
            uint256 priorState = wallet.state();
            vm.prank(founder);
            place.approve(payee, id);
            vm.prank(payee);
            place.transferFrom(founder, founder, id);
            assertEq(place.getApproved(id), address(0));
            assertEq(place.balanceOf(founder), 60);
            assertEq(place.receiptOf(id), receipt, "self-transfer changed public metadata");
            assertEq(place.ownershipEpoch(id), epoch + 1);
            assertNotEq(wallet.state(), priorState);
            assertEq(wallet.nonce(), 0);
            assertEq(wallet.isValidSigner(founder, abi.encode(epoch)), bytes4(0));
            assertEq(wallet.isValidSigner(founder, abi.encode(epoch + 1)), IERC6551PlaceAccount.isValidSigner.selector);
            vm.prank(payee);
            vm.expectRevert(Place.Unauthorized.selector);
            place.transferFrom(founder, payee, id);
        }
    }

    function test_wrongChainClaimRollsBackAndCanRetryOnDeploymentChain() public {
        address predicted = place.accountOf(61);
        vm.chainId(1);
        vm.prank(member);
        vm.expectRevert(PlaceAccounts.WrongAccountChain.selector);
        place.claimIndividual(new bytes32[](0));
        assertFalse(place.claimedIndividual(member));
        assertEq(place.ownerOf(61), address(place));
        assertEq(place.claimantOf(61), address(0));
        assertEq(place.ownershipEpoch(61), 0);
        assertEq(place.nextIndividualId(), 61);
        assertEq(place.balanceOf(address(place)), 2940);
        assertEq(predicted.code.length, 0);
        vm.chainId(11155111);
        vm.prank(member);
        assertEq(place.claimIndividual(new bytes32[](0)), 61);
        assertEq(place.accountOf(61), predicted);
        assertTrue(place.isAccountActive(61));
    }

    function testFuzz_collectionRejectsValueOnEveryMutation(uint96 amountSeed) public {
        uint256 amount = bound(amountSeed, 1, 10 ether);
        vm.prank(founder);
        place.transferFrom(founder, member, 1);
        vm.deal(member, amount);
        bytes[] memory data = new bytes[](9);
        data[0] = abi.encodeCall(Place.claimIndividual, (new bytes32[](0)));
        data[1] = abi.encodeCall(Place.claimOrganisation, (new bytes32[](0)));
        data[2] = abi.encodeCall(Place.activateAccount, (1));
        data[3] = abi.encodeCall(Place.approve, (payee, 1));
        data[4] = abi.encodeCall(Place.setApprovalForAll, (payee, true));
        data[5] = abi.encodeCall(Place.transferFrom, (member, payee, 1));
        data[6] = abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", member, payee, 1);
        data[7] = abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)", member, payee, 1, hex"01");
        data[8] = "";
        for (uint256 i; i < data.length; ++i) {
            vm.prank(member);
            (bool ok,) = address(place).call{value: amount}(data[i]);
            assertFalse(ok, "nonpayable collection accepted ETH");
            assertEq(member.balance, amount);
            assertEq(address(place).balance, 0);
        }
        assertFalse(place.claimedIndividual(member));
        assertFalse(place.claimedOrganisation(member));
        assertEq(place.nextIndividualId(), 61);
        assertEq(place.nextOrganisationId(), 1531);
        assertEq(place.ownerOf(1), member);
        assertEq(place.getApproved(1), address(0));
        assertFalse(place.isApprovedForAll(member, payee));
    }
}
