// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {WalletGas} from "./WalletGas.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount} from "../../src/accounts/PlaceAccount.sol";

/// @dev A token-bound wallet and the foreign collection it is bound to. Both answers cost a chosen amount of gas.
contract CostlyBinding {
    uint256 public rounds;
    address public holder;

    function configure(uint256 rounds_, address holder_) external {
        rounds = rounds_;
        holder = holder_;
    }

    function _burn() private view {
        uint256 n = rounds;
        bytes32 h;
        for (uint256 i; i < n; ++i) {
            h = keccak256(abi.encode(h, i));
        }
        require(h != bytes32(uint256(1)));
    }

    function token() external view returns (uint256, address, uint256) {
        _burn();
        return (block.chainid, address(this), 0);
    }

    function ownerOf(uint256) external view returns (address) {
        _burn();
        return holder;
    }
}

/// @notice Grants and operator transfers read token() and ownerOf() through 50,000 gas probes. A probe that runs
/// short looks like an ordinary address, so a grant could be stored with a context that never matches again, or a
/// grant that ended could match. Approval events do not show that, so these tests also read the resulting state.
/// forge-config: default.fuzz.runs = 1000
contract PlaceGrantGasTest is WalletGas {
    Place private place;
    address private founder = makeAddr("grant founder");
    address private seller = makeAddr("grant seller");
    address private buyer = makeAddr("grant buyer");
    address private operator = makeAddr("grant operator");
    PlaceAccount private second;
    CostlyBinding private costly;

    function setUp() public {
        vm.chainId(11155111);
        bytes32 root = keccak256(abi.encodePacked(seller));
        place = new Place(root, root, founder);
        vm.startPrank(founder);
        place.transferFrom(founder, seller, 1);
        // Not the account Place registers: it is found only by its token() answer.
        second = new PlaceAccount(block.chainid, address(place), 1, bytes32(0));
        costly = new CostlyBinding();
        costly.configure(0, address(second));
        place.transferFrom(founder, address(second), 2);
        place.transferFrom(founder, address(costly), 3);
        vm.stopPrank();
        costly.configure(_mostRounds(), address(second));
    }

    /// The most work that still answers inside the probe's cap.
    function _mostRounds() private returns (uint256 fits) {
        uint256 fails = 2000;
        while (fits + 1 < fails) {
            uint256 mid = (fits + fails) / 2;
            costly.configure(mid, address(second));
            (bool a,) = address(costly).staticcall{gas: 49_000}(abi.encodeCall(CostlyBinding.token, ()));
            (bool b,) = address(costly).staticcall{gas: 49_000}(abi.encodeCall(CostlyBinding.ownerOf, (0)));
            if (a && b) fits = mid;
            else fails = mid;
        }
        assertGt(fits, 50, "probe calibration");
    }

    function _leastGas(address from, bytes memory data) private returns (uint256 passes) {
        uint256 start = vm.snapshotState();
        uint256 reverts;
        passes = GAS_TO_SPARE;
        while (reverts + 1 < passes) {
            uint256 mid = (reverts + passes) / 2;
            vm.prank(from);
            (bool ok,) = address(place).call{gas: mid}(data);
            vm.revertToState(start);
            if (ok) passes = mid;
            else reverts = mid;
        }
        vm.revertToStateAndDelete(start);
    }

    function _grantAtLeastGas(address from, bytes memory data) private {
        assertSameAtWalletGas(from, address(place), data);
        uint256 gas_ = _leastGas(from, data);
        vm.prank(from);
        (bool ok,) = address(place).call{gas: gas_}(data);
        assertTrue(ok, "reverts at a wallet's gas");
    }

    function test_walletGasOperatorGrantsTakeEffect() public {
        address[2] memory wallets = [address(second), address(costly)];
        for (uint256 i; i < 2; ++i) {
            _grantAtLeastGas(founder, abi.encodeCall(Place.setApprovalForAll, (wallets[i], true)));
            assertTrue(place.isApprovedForAll(founder, wallets[i]), "grant to a wallet has no effect");
            _grantAtLeastGas(wallets[i], abi.encodeCall(Place.setApprovalForAll, (operator, true)));
            assertTrue(place.isApprovedForAll(wallets[i], operator), "grant from a wallet has no effect");
            _grantAtLeastGas(wallets[i], abi.encodeCall(Place.setApprovalForAll, (operator, false)));
            assertFalse(place.isApprovedForAll(wallets[i], operator), "revocation has no effect");
        }
    }

    function test_walletGasTokenGrantsTakeEffect() public {
        address[2] memory wallets = [address(second), address(costly)];
        for (uint256 i; i < 2; ++i) {
            _grantAtLeastGas(founder, abi.encodeCall(Place.approve, (wallets[i], 10 + i)));
            assertEq(place.getApproved(10 + i), wallets[i], "grant to a wallet has no effect");
            _grantAtLeastGas(wallets[i], abi.encodeCall(Place.approve, (operator, 2 + i)));
            assertEq(place.getApproved(2 + i), operator, "grant from a wallet has no effect");
        }
    }

    function test_walletGasOperatorActsForWallets() public {
        address[2] memory wallets = [address(second), address(costly)];
        for (uint256 i; i < 2; ++i) {
            vm.prank(wallets[i]);
            place.setApprovalForAll(operator, true);
            _grantAtLeastGas(operator, abi.encodeCall(Place.approve, (buyer, 2 + i)));
            assertEq(place.getApproved(2 + i), buyer, "operator's token grant has no effect");
            _grantAtLeastGas(operator, abi.encodeCall(Place.transferFrom, (wallets[i], buyer, 2 + i)));
            assertEq(place.ownerOf(2 + i), buyer);
        }
    }

    /// At whatever gas a grant succeeds, it works.
    function testFuzz_successfulGrantIsEffectiveAtAnyGas(uint256 gasSeed, uint256 roundSeed, bool outgoing) public {
        costly.configure(bound(roundSeed, 0, costly.rounds()), address(second));
        address from = outgoing ? address(costly) : founder;
        address to = outgoing ? operator : address(costly);
        bytes memory data = abi.encodeCall(Place.setApprovalForAll, (to, true));
        uint256 least = _leastGas(from, data);
        vm.prank(from);
        (bool ok,) = address(place).call{gas: bound(gasSeed, least, least + 200_000)}(data);
        if (ok) assertTrue(place.isApprovedForAll(from, to), "successful grant has no effect");
        else assertFalse(place.isApprovedForAll(from, to));
    }

    /// The seller of the seat cannot revive ended grants by starving the probes that end them.
    function test_endedGrantsStayUnusableAtEveryGasLimit() public {
        address[2] memory wallets = [address(second), address(costly)];
        for (uint256 i; i < 2; ++i) {
            vm.startPrank(wallets[i]);
            place.setApprovalForAll(operator, true);
            place.approve(operator, 2 + i);
            vm.stopPrank();
        }
        vm.prank(seller);
        place.transferFrom(seller, buyer, 1);
        for (uint256 i; i < 2; ++i) {
            bytes memory pull = abi.encodeCall(Place.transferFrom, (wallets[i], operator, 2 + i));
            bytes memory grant = abi.encodeCall(Place.approve, (seller, 2 + i));
            for (uint256 gas_ = 5_000; gas_ < 600_000; gas_ += 397) {
                vm.prank(operator);
                (bool ok,) = address(place).call{gas: gas_}(pull);
                assertFalse(ok, "ended grant moved a place");
                vm.prank(operator);
                (ok,) = address(place).call{gas: gas_}(grant);
                assertFalse(ok, "ended grant approved a spender");
            }
            assertEq(place.ownerOf(2 + i), wallets[i]);
            assertEq(place.getApproved(2 + i), address(0));
        }
    }

    /// Grants of a local account under a foreign token's wallet end when that token changes hands.
    function test_accountBelowForeignWalletFollowsForeignHolder() public {
        vm.startPrank(founder);
        address inner = place.activateAccount(4);
        place.transferFrom(founder, address(costly), 4);
        place.transferFrom(founder, inner, 5);
        vm.stopPrank();
        vm.startPrank(inner);
        place.setApprovalForAll(operator, true);
        place.approve(operator, 5);
        vm.stopPrank();
        assertTrue(place.isApprovedForAll(inner, operator));
        assertEq(place.getApproved(5), operator);
        costly.configure(0, buyer);
        assertFalse(place.isApprovedForAll(inner, operator), "foreign holder changed");
        assertEq(place.getApproved(5), address(0), "foreign holder changed");
        vm.prank(operator);
        vm.expectRevert(Place.Unauthorized.selector);
        place.transferFrom(inner, operator, 5);
    }

    /// A wallet whose control loops back to itself never resolves: it gets no grant and the views stay readable.
    function test_unresolvableForeignWalletCannotTakePartInGrants() public {
        costly.configure(0, address(costly));
        vm.startPrank(founder);
        vm.expectRevert(abi.encodeWithSignature("AccountChainTooDeep()"));
        place.setApprovalForAll(address(costly), true);
        vm.expectRevert(abi.encodeWithSignature("AccountChainTooDeep()"));
        place.approve(address(costly), 10);
        place.setApprovalForAll(address(costly), false);
        vm.stopPrank();
        assertFalse(place.isApprovedForAll(founder, address(costly)));
        assertEq(place.getApproved(10), address(0));
        // Its own places are not locked in.
        vm.prank(address(costly));
        place.transferFrom(address(costly), buyer, 3);
        assertEq(place.ownerOf(3), buyer);
    }
}
