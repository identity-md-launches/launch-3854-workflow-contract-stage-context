// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {WalletGas} from "./WalletGas.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount} from "../../src/accounts/PlaceAccount.sol";

contract GasReceiver {
    uint256 public received;
    event Received(address operator, address from, uint256 id, bytes data);

    function onERC721Received(address operator, address from, uint256 id, bytes calldata data)
        external
        returns (bytes4)
    {
        ++received;
        emit Received(operator, from, id, data);
        return this.onERC721Received.selector;
    }

    // A contract owner accepting one explicitly configured digest, without any signing key.
    bytes32 public permittedDigest;

    function permit(bytes32 digest) external {
        permittedDigest = digest;
    }

    function isValidSignature(bytes32 digest, bytes calldata signature) external view returns (bytes4) {
        return digest == permittedDigest && keccak256(signature) == keccak256(hex"010203")
            ? bytes4(0x1626ba7e)
            : bytes4(0xffffffff);
    }
}

contract GasPaymentTarget {
    uint256 public total;
    event Paid(uint256 amount, bytes data);

    function pay(bytes calldata data) external payable returns (bytes memory) {
        total += msg.value;
        emit Paid(msg.value, data);
        return data;
    }
}

/// @notice Every state-changing launch entry point reaching capped probes or caught calls.
/// The supplied helper compares return bytes and all logs at minimum successful gas.
contract PlaceWalletGasTest is WalletGas {
    Place private place;
    address private founder;
    address private member;
    address private relayer;
    uint256 private constant MEMBER_KEY = 0x123456;

    function setUp() public {
        vm.chainId(11155111);
        founder = makeAddr("gas founder");
        member = vm.addr(MEMBER_KEY);
        relayer = makeAddr("gas relayer");
        bytes32 root = keccak256(abi.encodePacked(member));
        place = new Place(root, root, founder);
    }

    function test_walletGasIndividualClaim() public {
        assertSameAtWalletGas(member, address(place), abi.encodeCall(Place.claimIndividual, (new bytes32[](0))));
        assertFalse(place.claimedIndividual(member), "helper must restore claim state");
        assertEq(place.accountOf(61).code.length, 0, "helper must restore CREATE2 deployment");
    }

    function test_walletGasOrganisationClaim() public {
        assertSameAtWalletGas(member, address(place), abi.encodeCall(Place.claimOrganisation, (new bytes32[](0))));
    }

    function test_walletGasContractClaimsAndCallbacks() public {
        GasReceiver receiver = new GasReceiver();
        bytes32 root = keccak256(abi.encodePacked(address(receiver)));
        Place other = new Place(root, root, founder);
        assertSameAtWalletGas(
            address(receiver), address(other), abi.encodeCall(Place.claimIndividual, (new bytes32[](0)))
        );
        assertSameAtWalletGas(
            address(receiver), address(other), abi.encodeCall(Place.claimOrganisation, (new bytes32[](0)))
        );
        assertEq(receiver.received(), 0);
    }

    function test_walletGasFounderActivation() public {
        assertSameAtWalletGas(founder, address(place), abi.encodeCall(Place.activateAccount, (60)));
    }

    function test_walletGasContractOwnedFounderActivation() public {
        GasReceiver receiver = new GasReceiver();
        vm.prank(founder);
        place.transferFrom(founder, address(receiver), 1);
        assertSameAtWalletGas(address(receiver), address(place), abi.encodeCall(Place.activateAccount, (1)));
    }

    function test_walletGasTransferAndBothSafeOverloads() public {
        GasReceiver receiver = new GasReceiver();
        assertSameAtWalletGas(
            founder, address(place), abi.encodeCall(Place.transferFrom, (founder, address(receiver), 1))
        );
        assertSameAtWalletGas(
            founder,
            address(place),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", founder, address(receiver), 1)
        );
        assertSameAtWalletGas(
            founder,
            address(place),
            abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,bytes)", founder, address(receiver), 1, hex"010203"
            )
        );
    }

    function test_walletGasForeignAccountRecipientUsesBothFixedGasProbes() public {
        bytes32 root = keccak256(abi.encodePacked(member));
        Place foreign = new Place(root, root, member);
        vm.prank(member);
        address recipient = foreign.activateAccount(1);
        assertSameAtWalletGas(founder, address(place), abi.encodeCall(Place.transferFrom, (founder, recipient, 1)));
        assertSameAtWalletGas(
            founder,
            address(place),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", founder, recipient, 1)
        );
        assertSameAtWalletGas(
            founder,
            address(place),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)", founder, recipient, 1, hex"ff")
        );
    }

    function _account() private returns (PlaceAccount wallet) {
        vm.prank(member);
        place.claimIndividual(new bytes32[](0));
        wallet = PlaceAccount(payable(place.accountOf(61)));
        vm.deal(address(wallet), 2 ether);
    }

    function test_walletGasDirectExecution() public {
        PlaceAccount wallet = _account();
        GasPaymentTarget target = new GasPaymentTarget();
        bytes memory data = abi.encodeCall(GasPaymentTarget.pay, (hex"001122"));
        assertSameAtWalletGas(
            member, address(wallet), abi.encodeCall(PlaceAccount.execute, (address(target), 1 ether, data, uint8(0)))
        );
        assertEq(wallet.nonce(), 0);
        assertEq(address(wallet).balance, 2 ether);
        assertEq(target.total(), 0);
    }

    function test_walletGasExecutionWithAttachedValue() public {
        PlaceAccount wallet = _account();
        vm.deal(member, 1 ether);
        assertSameAtWalletGas(
            member,
            address(wallet),
            1 ether,
            abi.encodeCall(PlaceAccount.execute, (relayer, 3 ether, bytes(""), uint8(0)))
        );
    }

    function test_walletGasSignedExecution() public {
        PlaceAccount wallet = _account();
        GasPaymentTarget target = new GasPaymentTarget();
        bytes memory data = abi.encodeCall(GasPaymentTarget.pay, (hex"001122"));
        uint256 deadline = block.timestamp + 1 days;
        bytes32 digest = wallet.executionDigest(address(target), 1 ether, data, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(MEMBER_KEY, digest);
        assertSameAtWalletGas(
            relayer,
            address(wallet),
            abi.encodeCall(
                PlaceAccount.executeWithSignature, (address(target), 1 ether, data, deadline, abi.encodePacked(r, s, v))
            )
        );
    }

    function test_walletGasContractOwnerSignature() public {
        PlaceAccount wallet = _account();
        GasReceiver receiver = new GasReceiver();
        vm.prank(member);
        place.safeTransferFrom(member, address(receiver), 61);
        uint256 deadline = block.timestamp + 1 days;
        receiver.permit(wallet.executionDigest(relayer, 1 ether, "", deadline));
        assertSameAtWalletGas(
            relayer,
            address(wallet),
            abi.encodeCall(PlaceAccount.executeWithSignature, (relayer, 1 ether, bytes(""), deadline, hex"010203"))
        );
    }
}
