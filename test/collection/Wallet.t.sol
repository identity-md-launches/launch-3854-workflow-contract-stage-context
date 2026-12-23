// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture} from "./Place.t.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount} from "../../src/accounts/PlaceAccount.sol";
import {PlaceAccounts} from "../../src/accounts/PlaceAccounts.sol";

contract WalletTest is Fixture {
    function testPredictionAndCreator() public {
        bytes32 salt = keccak256(abi.encode("PST_PLACE_ACCOUNT_V1", block.chainid, address(p), uint256(61)));
        bytes32 initHash = keccak256(
            abi.encodePacked(type(PlaceAccount).creationCode, abi.encode(block.chainid, address(p), uint256(61), salt))
        );
        address predicted =
            address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(p), salt, initHash)))));
        require(vm.getNonce(address(p)) == 1 && p.accountOf(61) == predicted && p.accountSalt(61) == salt);
        require(!p.isAccountActive(61) && predicted.code.length == 0);
        take();
        require(p.isAccountActive(61) && p.accountOf(61) == predicted && !p.isAccountActive(62));
        PlaceAccount.Binding memory b = PlaceAccount(payable(predicted)).binding();
        require(b.creator == address(p) && b.collection == address(p) && b.implementation == predicted);
        require(
            b.provenance
                == keccak256(
                    abi.encode(
                        "PST_PLACE_ACCOUNT_V1",
                        block.chainid,
                        address(p),
                        uint256(61),
                        predicted,
                        address(p),
                        A,
                        A,
                        uint256(1),
                        block.number
                    )
                )
        );
    }

    function testOperatorCycles() public {
        p = new Place(pair(ROOT, leaf(B)), ROOT, F);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leaf(B);
        vm.prank(A);
        p.claimIndividual(proof);
        proof[0] = ROOT;
        vm.prank(B);
        p.claimIndividual(proof);
        address first = p.accountOf(61);
        address second = p.accountOf(62);
        vm.prank(A);
        p.approve(C, 61);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 61, first));
        vm.prank(C);
        p.transferFrom(A, first, 61);
        require(p.getApproved(61) == C && p.ownershipEpoch(61) == 1);
        vm.prank(C);
        p.safeTransferFrom(A, second, 61);
        vm.prank(B);
        p.setApprovalForAll(C, true);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 62, first));
        vm.prank(C);
        p.safeTransferFrom(B, first, 62, hex"01");
        require(p.ownerOf(62) == B && p.ownershipEpoch(62) == 1 && p.balanceOf(first) == 0);
    }

    function testApprovalsFollowSeatOwnership() public {
        vm.startPrank(F);
        address account = p.activateAccount(1);
        p.transferFrom(F, account, 2);
        p.approve(account, 3);
        p.setApprovalForAll(account, true);
        vm.stopPrank();

        vm.startPrank(account);
        p.approve(C, 2);
        p.setApprovalForAll(C, true);
        vm.stopPrank();
        require(p.getApproved(3) == account && p.isApprovedForAll(F, account), "incoming grants");
        require(p.getApproved(2) == C && p.isApprovedForAll(account, C), "outgoing grants");

        vm.prank(F);
        p.transferFrom(F, B, 1);
        require(!p.isApprovedForAll(account, C), "owner epoch changed");
        require(p.getApproved(2) == address(0), "nested place approval");
        require(!p.isApprovedForAll(F, account), "operator epoch changed");
        require(p.getApproved(3) == address(0), "spender epoch changed");

        // A stale caller must fail authorization even for a request that could never deliver a place.
        vm.startPrank(C);
        vm.expectRevert(Place.Unauthorized.selector);
        p.approve(address(0), 2);
        vm.expectRevert(Place.Unauthorized.selector);
        p.transferFrom(account, address(0), 2);
        vm.stopPrank();
        vm.startPrank(account);
        vm.expectRevert(Place.Unauthorized.selector);
        p.approve(address(0), 3);
        vm.expectRevert(Place.Unauthorized.selector);
        p.transferFrom(F, address(0), 3);
        vm.stopPrank();

        vm.prank(B);
        p.transferFrom(B, F, 1);
        require(!p.isApprovedForAll(account, C) && !p.isApprovedForAll(F, account), "old operator grant");
        require(p.getApproved(2) == address(0) && p.getApproved(3) == address(0), "old token grant");

        vm.prank(account);
        p.setApprovalForAll(C, true);
        vm.prank(C);
        p.approve(B, 2);
        vm.prank(B);
        p.transferFrom(account, F, 2);
        require(p.ownerOf(2) == F && p.getApproved(2) == address(0), "renewed grant");
    }

    function testPredictedSpenderAndLocalAncestors() public {
        address inner = p.accountOf(1);
        address outer = p.accountOf(2);
        vm.startPrank(F);
        p.approve(inner, 3);
        p.setApprovalForAll(inner, true);
        p.activateAccount(1);
        require(p.getApproved(3) == inner && p.isApprovedForAll(F, inner), "first activation");
        p.activateAccount(2);
        p.transferFrom(F, outer, 1);
        require(p.getApproved(3) == address(0) && !p.isApprovedForAll(F, inner), "inner seat moved");
        p.transferFrom(F, inner, 4);
        p.approve(inner, 3);
        p.setApprovalForAll(inner, true);
        vm.stopPrank();

        vm.startPrank(inner);
        p.setApprovalForAll(C, true);
        p.approve(C, 4);
        vm.stopPrank();
        vm.startPrank(F);
        p.transferFrom(F, B, 5);
        require(p.getApproved(3) == inner && p.isApprovedForAll(F, inner), "unrelated move");
        require(p.getApproved(4) == C && p.isApprovedForAll(inner, C), "unrelated move");
        p.transferFrom(F, B, 2);
        vm.stopPrank();
        require(p.getApproved(3) == address(0) && !p.isApprovedForAll(F, inner), "spender's parent moved");
        require(p.getApproved(4) == address(0) && !p.isApprovedForAll(inner, C), "owner's parent moved");
    }

    function testApprovalDepthLimit() public {
        address operator = p.accountOf(1);
        vm.startPrank(F);
        // Build from the inside out. A later move of an ancestor can lengthen an existing path.
        for (uint256 i = 1; i <= 32; ++i) {
            address parent = p.accountOf(i + 1);
            p.transferFrom(F, parent, i);
        }
        p.setApprovalForAll(operator, true);
        p.approve(operator, 34);
        require(p.isApprovedForAll(F, operator) && p.getApproved(34) == operator, "32 local seats");
        p.transferFrom(F, B, 33);
        require(!p.isApprovedForAll(F, operator) && p.getApproved(34) == address(0), "unresolved grants");
        vm.expectRevert(PlaceAccounts.AccountChainTooDeep.selector);
        p.setApprovalForAll(operator, true);
        vm.expectRevert(PlaceAccounts.AccountChainTooDeep.selector);
        p.approve(operator, 34);
        p.setApprovalForAll(operator, false);
        p.approve(address(0), 34);
        p.transferFrom(F, B, 34);
        vm.stopPrank();
        require(p.ownerOf(34) == B, "owner transfer");
    }

    function testForeignCycle() public {
        take();
        Place other = new Place(leaf(B), ROOT, F);
        vm.prank(B);
        other.claimIndividual(empty);
        address first = p.accountOf(61);
        address second = other.accountOf(61);
        vm.prank(A);
        p.transferFrom(A, second, 61);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 61, first));
        vm.prank(B);
        other.safeTransferFrom(B, first, 61);
        require(other.ownerOf(61) == B && p.ownerOf(61) == second);
    }

    function sign(uint256 key, bytes32 digest) private returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function testAuthorityAfterResaleAndReturn() public {
        uint256 key = 12345;
        address seller = vm.addr(key);
        p = new Place(leaf(seller), ROOT, F);
        vm.prank(seller);
        p.claimIndividual(empty);
        PlaceAccount wallet = PlaceAccount(payable(p.accountOf(61)));
        vm.deal(address(wallet), 2);
        bytes32 hash = keccak256("place");
        uint256 deadline = block.timestamp + 1 days;
        bytes memory validation = sign(key, wallet.validationDigest(hash));
        bytes memory payment = sign(key, wallet.executionDigest(C, 1, "", deadline));
        require(wallet.isValidSignature(hash, validation) == 0x1626ba7e);
        vm.prank(seller);
        p.transferFrom(seller, B, 61);
        require(p.claimantOf(61) == seller && wallet.isValidSignature(hash, validation) == 0xffffffff);
        vm.expectRevert(PlaceAccount.NotCurrentOwner.selector);
        vm.prank(seller);
        wallet.execute(C, 1, "", 0);
        vm.expectRevert(PlaceAccount.InvalidSignature.selector);
        wallet.executeWithSignature(C, 1, "", deadline, payment);
        vm.prank(B);
        p.transferFrom(B, seller, 61);
        require(wallet.nonce() == 0 && p.ownershipEpoch(61) == 3 && wallet.owner() == seller);
        require(wallet.isValidSignature(hash, validation) == 0xffffffff);
        vm.expectRevert(PlaceAccount.InvalidSignature.selector);
        wallet.executeWithSignature(C, 1, "", deadline, payment);
        payment = sign(key, wallet.executionDigest(C, 1, "", deadline));
        wallet.executeWithSignature(C, 1, "", deadline, payment);
        vm.prank(seller);
        p.transferFrom(seller, B, 61);
        vm.prank(B);
        wallet.execute(C, 1, "", 0);
        require(C.balance == 2 && wallet.nonce() == 2 && wallet.activationClaimant() == seller);
    }

    function testFounderActivation() public {
        address predicted = p.accountOf(7);
        require(!p.isAccountActive(7) && predicted.code.length == 0);
        vm.expectRevert(Place.Unauthorized.selector);
        p.activateAccount(7);
        // Approval is not ownership, and nobody owns a pool's place yet.
        vm.prank(F);
        p.setApprovalForAll(C, true);
        vm.prank(C);
        vm.expectRevert(Place.Unauthorized.selector);
        p.activateAccount(7);
        vm.prank(F);
        vm.expectRevert(Place.Unauthorized.selector);
        p.activateAccount(61);
        vm.prank(F);
        require(p.activateAccount(7) == predicted);
        require(p.isAccountActive(7) && predicted.code.length != 0 && !p.isAccountActive(8));
        vm.prank(F);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.AccountAlreadyActive.selector, 7));
        p.activateAccount(7);

        PlaceAccount wallet = PlaceAccount(payable(predicted));
        require(wallet.owner() == F && wallet.activationOwner() == F && wallet.activationEpoch() == 1);
        require(wallet.activationClaimant() == address(0) && p.claimantOf(7) == address(0));
        require(p.ownerOf(7) == F && p.balanceOf(F) == 60 && p.nextIndividualId() == 61);
        vm.deal(predicted, 2);
        vm.prank(F);
        wallet.execute(C, 1, "", 0);
        vm.prank(F);
        p.transferFrom(F, B, 7);
        vm.prank(F);
        vm.expectRevert(PlaceAccount.NotCurrentOwner.selector);
        wallet.execute(C, 1, "", 0);
        vm.prank(B);
        wallet.execute(C, 1, "", 0);
        require(C.balance == 2 && wallet.owner() == B);
        // A claimed place already has its account.
        take();
        vm.prank(A);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.AccountAlreadyActive.selector, 61));
        p.activateAccount(61);
    }

    function testBuyerActivatesFounderPlace() public {
        vm.prank(F);
        p.transferFrom(F, B, 7);
        require(!p.isAccountActive(7));
        vm.prank(F);
        vm.expectRevert(Place.Unauthorized.selector);
        p.activateAccount(7);
        vm.prank(B);
        PlaceAccount wallet = PlaceAccount(payable(p.activateAccount(7)));
        require(p.isAccountActive(7) && wallet.owner() == B && wallet.activationEpoch() == 2);
    }

    function testFounderActivationNeedsDeploymentChain() public {
        vm.chainId(1);
        vm.prank(F);
        vm.expectRevert(PlaceAccounts.WrongAccountChain.selector);
        p.activateAccount(7);
    }

    /// No order of transfers may leave places owning each other, even before their accounts exist.
    function testFounderCyclesBeforeActivation() public {
        address first = p.accountOf(1);
        address second = p.accountOf(2);
        address third = p.accountOf(3);
        vm.startPrank(F);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 1, first));
        p.transferFrom(F, first, 1);
        p.transferFrom(F, second, 1);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 2, first));
        p.transferFrom(F, first, 2);
        p.transferFrom(F, third, 2);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 3, first));
        p.transferFrom(F, first, 3);
        require(!p.isAccountActive(1) && !p.isAccountActive(2) && first.code.length == 0);
        // The holder of the outermost place can still open the chain from the outside in.
        p.activateAccount(3);
        PlaceAccount(payable(third)).execute(address(p), 0, abi.encodeCall(Place.activateAccount, (2)), 0);
        bytes memory inner =
            abi.encodeCall(PlaceAccount.execute, (address(p), 0, abi.encodeCall(Place.activateAccount, (1)), 0));
        PlaceAccount(payable(third)).execute(second, 0, inner, 0);
        vm.stopPrank();
        require(p.isAccountActive(1) && p.isAccountActive(2) && p.isAccountActive(3));
        require(PlaceAccount(payable(first)).owner() == second);
    }

    function testClaimedAndFounderCycle() public {
        take();
        address seven = p.accountOf(7);
        address claimedAccount = p.accountOf(61);
        vm.prank(F);
        p.transferFrom(F, claimedAccount, 7);
        vm.prank(A);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.InvalidAccountRecipient.selector, 61, seven));
        p.transferFrom(A, seven, 61);
        require(p.ownerOf(61) == A);
    }

    address constant BUYER = address(0xb0b);

    /// Anyone can deploy another wallet for a seat. Its grants must end with the seat, like the registered account's.
    function testSecondWalletGrantsEndWithSeat() public {
        vm.startPrank(F);
        p.transferFrom(F, B, 5);
        p.transferFrom(F, B, 6);
        p.transferFrom(F, B, 7);
        vm.stopPrank();
        vm.startPrank(B);
        PlaceAccount second = new PlaceAccount(block.chainid, address(p), 5, bytes32(0));
        require(second.creator() == B && address(second) != p.accountOf(5) && !p.isAccountActive(5), "second wallet");
        p.transferFrom(B, address(second), 6);
        p.transferFrom(B, address(second), 7);
        second.execute(address(p), 0, abi.encodeCall(p.setApprovalForAll, (B, true)), 0);
        second.execute(address(p), 0, abi.encodeCall(p.approve, (C, 7)), 0);
        vm.stopPrank();
        vm.startPrank(F);
        p.setApprovalForAll(address(second), true);
        p.approve(address(second), 10);
        // Another seat changing hands leaves these grants alone.
        p.transferFrom(F, A, 9);
        vm.stopPrank();
        require(p.isApprovedForAll(address(second), B) && p.getApproved(7) == C, "grants from the wallet");
        require(p.isApprovedForAll(F, address(second)) && p.getApproved(10) == address(second), "grants to it");

        vm.prank(B);
        p.transferFrom(B, BUYER, 5);
        require(second.owner() == BUYER && p.ownerOf(6) == address(second) && p.ownerOf(7) == address(second));
        require(!p.isApprovedForAll(address(second), B) && p.getApproved(7) == address(0), "seller's grants ended");
        require(!p.isApprovedForAll(F, address(second)) && p.getApproved(10) == address(0), "grants to it ended");
        vm.expectRevert(Place.Unauthorized.selector);
        vm.prank(B);
        p.transferFrom(address(second), B, 6);
        vm.expectRevert(Place.Unauthorized.selector);
        vm.prank(C);
        p.safeTransferFrom(address(second), C, 7);
        bytes memory pull = abi.encodeCall(p.transferFrom, (F, BUYER, 10));
        vm.expectRevert(
            abi.encodeWithSelector(
                PlaceAccount.CallFailed.selector, abi.encodeWithSelector(Place.Unauthorized.selector)
            )
        );
        vm.prank(BUYER);
        second.execute(address(p), 0, pull, 0);

        // The buyer's own grant is bound to the seat as it is now.
        vm.prank(BUYER);
        second.execute(address(p), 0, abi.encodeCall(p.setApprovalForAll, (C, true)), 0);
        vm.prank(C);
        p.transferFrom(address(second), C, 6);
        require(p.ownerOf(6) == C && p.isApprovedForAll(address(second), C));
    }

    function testAccountBehindSecondWalletFollowsSeat() public {
        vm.startPrank(F);
        p.transferFrom(F, B, 5);
        p.transferFrom(F, B, 6);
        p.transferFrom(F, B, 7);
        vm.stopPrank();
        vm.startPrank(B);
        PlaceAccount second = new PlaceAccount(block.chainid, address(p), 5, bytes32(0));
        address inner = p.activateAccount(6);
        p.transferFrom(B, inner, 7);
        p.transferFrom(B, address(second), 6);
        bytes memory grant =
            abi.encodeCall(PlaceAccount.execute, (address(p), 0, abi.encodeCall(p.setApprovalForAll, (B, true)), 0));
        second.execute(inner, 0, grant, 0);
        require(p.isApprovedForAll(inner, B), "granted through the second wallet");
        p.transferFrom(B, BUYER, 5);
        vm.stopPrank();
        require(PlaceAccount(payable(inner)).owner() == address(second) && second.owner() == BUYER);
        require(!p.isApprovedForAll(inner, B), "ended with seat 5");
        vm.expectRevert(Place.Unauthorized.selector);
        vm.prank(B);
        p.transferFrom(inner, B, 7);
    }

    /// A wallet bound to another collection's token follows that token's holder, and any local seat above it.
    function testForeignTokenWalletGrantsFollowItsHolder() public {
        ForeignTokens nft = new ForeignTokens();
        BoundWallet wallet = new BoundWallet(block.chainid, address(nft), 9);
        vm.prank(F);
        p.transferFrom(F, B, 5);
        vm.prank(B);
        address seatAccount = p.activateAccount(5);
        nft.give(9, seatAccount);
        vm.prank(F);
        p.transferFrom(F, address(wallet), 6);
        wallet.run(address(p), abi.encodeCall(p.setApprovalForAll, (B, true)));
        wallet.run(address(p), abi.encodeCall(p.approve, (C, 6)));
        require(p.isApprovedForAll(address(wallet), B) && p.getApproved(6) == C, "granted");

        vm.prank(B);
        p.transferFrom(B, BUYER, 5);
        require(!p.isApprovedForAll(address(wallet), B) && p.getApproved(6) == address(0), "ended with seat 5");
        vm.expectRevert(Place.Unauthorized.selector);
        vm.prank(B);
        p.transferFrom(address(wallet), B, 6);

        wallet.run(address(p), abi.encodeCall(p.setApprovalForAll, (C, true)));
        require(p.isApprovedForAll(address(wallet), C), "renewed");
        nft.give(9, A);
        require(!p.isApprovedForAll(address(wallet), C), "ended with the foreign token's holder");
        vm.expectRevert(Place.Unauthorized.selector);
        vm.prank(C);
        p.transferFrom(address(wallet), C, 6);
    }

    /// Replies that name nothing on this chain leave a wallet an ordinary party. The views never revert on them.
    function testUnresolvedBindingsStayOrdinaryParties() public {
        address malformed = address(new MalformedReplies());
        address[7] memory parties = [
            address(new BoundWallet(block.chainid, address(p), 0)),
            address(new BoundWallet(block.chainid, address(p), 3001)),
            address(new BoundWallet(block.chainid + 1, address(p), 5)),
            address(new BoundWallet(block.chainid, address(0xdead01), 1)),
            address(new BoundWallet(block.chainid, address(p), 61)),
            malformed,
            address(new BoundWallet(block.chainid, malformed, 1))
        ];
        vm.startPrank(F);
        for (uint256 i; i < parties.length; ++i) {
            p.setApprovalForAll(parties[i], true);
            p.approve(parties[i], i + 1);
        }
        // Seats 5 and 61 are named by wallets on another chain and in the pool. Neither controls anything yet.
        p.transferFrom(F, B, 59);
        p.transferFrom(F, B, 60);
        vm.stopPrank();
        for (uint256 i; i < parties.length; ++i) {
            require(p.isApprovedForAll(F, parties[i]) && p.getApproved(i + 1) == parties[i], "ordinary party");
            vm.prank(parties[i]);
            p.transferFrom(F, C, i + 1);
        }
        // A malformed token() reply is an ordinary recipient. A token whose holder cannot be read is refused.
        vm.startPrank(F);
        p.transferFrom(F, malformed, 12);
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.AccountControlUnavailable.selector, 13));
        p.transferFrom(F, parties[6], 13);
        // The claim of place 61 gives that wallet a controller, so what F granted before it has ended.
        p.approve(parties[4], 11);
        vm.stopPrank();
        take();
        require(!p.isApprovedForAll(F, parties[4]) && p.getApproved(11) == address(0), "pool seat claimed");
    }

    function testForeignTokenZeroWallet() public {
        ForeignTokens nft = new ForeignTokens();
        nft.give(0, C);
        BoundWallet wallet = new BoundWallet(block.chainid, address(nft), 0);
        p = new Place(leaf(address(wallet)), ROOT, F);
        vm.prank(address(wallet));
        require(p.claimIndividual(empty) == 61);
        vm.startPrank(F);
        p.transferFrom(F, address(wallet), 1);
        p.safeTransferFrom(F, address(wallet), 2);
        require(p.balanceOf(address(wallet)) == 3 && p.ownerOf(2) == address(wallet));
        // Place 0 of this collection does not exist, so a wallet bound to it is still refused.
        address local = address(new BoundWallet(block.chainid, address(p), 0));
        vm.expectRevert(abi.encodeWithSelector(PlaceAccounts.AccountControlUnavailable.selector, 3));
        p.transferFrom(F, local, 3);
        vm.stopPrank();
    }

    /// The owner's ERC-1271 check gets 50,000 gas. Two place accounts above an account fit in it, a third does not.
    function testNestedOwnerSignatureLimit() public {
        uint256 key = 0xA11CE;
        address holder = vm.addr(key);
        p = new Place(ROOT, ROOT, holder);
        PlaceAccount[4] memory w;
        vm.startPrank(holder);
        for (uint256 i; i < 4; ++i) {
            w[i] = PlaceAccount(payable(p.activateAccount(i + 1)));
        }
        p.transferFrom(holder, address(w[1]), 1);
        p.transferFrom(holder, address(w[2]), 2);
        vm.stopPrank();
        bytes32 h = keccak256("order");
        bytes32 digest = w[2].validationDigest(w[1].validationDigest(w[0].validationDigest(h)));
        require(w[0].isValidSignature(h, sign(key, digest)) == 0x1626ba7e, "two account owners");

        vm.prank(holder);
        p.transferFrom(holder, address(w[3]), 3);
        digest = w[3].validationDigest(w[2].validationDigest(w[1].validationDigest(w[0].validationDigest(h))));
        require(w[0].isValidSignature(h, sign(key, digest)) == 0xffffffff, "three account owners");
        require(
            w[1].isValidSignature(h, sign(key, w[3].validationDigest(w[2].validationDigest(w[1].validationDigest(h)))))
                == 0x1626ba7e
        );

        // The holder still drives the innermost account with nested calls.
        vm.deal(address(w[0]), 1);
        bytes memory call = abi.encodeCall(PlaceAccount.execute, (C, 1, "", 0));
        call = abi.encodeCall(PlaceAccount.execute, (address(w[0]), 0, call, 0));
        call = abi.encodeCall(PlaceAccount.execute, (address(w[1]), 0, call, 0));
        vm.prank(holder);
        w[3].execute(address(w[2]), 0, call, 0);
        require(C.balance == 1 && w[0].nonce() == 1);
    }
}

contract ForeignTokens {
    mapping(uint256 => address) public ownerOf;

    function give(uint256 id, address holder) external {
        ownerOf[id] = holder;
    }
}

/// A token-bound wallet of some other implementation. Anyone can drive it: the tests need only its binding.
contract BoundWallet {
    uint256 private immutable chain;
    address private immutable collection;
    uint256 private immutable id;

    constructor(uint256 chain_, address collection_, uint256 id_) {
        chain = chain_;
        collection = collection_;
        id = id_;
    }

    function token() external view returns (uint256, address, uint256) {
        return (chain, collection, id);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }

    function run(address to, bytes calldata data) external {
        (bool ok,) = to.call(data);
        require(ok, "run");
    }
}

/// Answers both probes with the right length and an address word no decoder accepts.
contract MalformedReplies {
    function token() external view returns (uint256, uint256, uint256) {
        return (block.chainid, type(uint256).max, 1);
    }

    function ownerOf(uint256) external pure returns (uint256) {
        return type(uint256).max;
    }
}
