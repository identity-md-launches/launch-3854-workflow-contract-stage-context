// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "../vendor/forge-std/src/Test.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount} from "../../src/accounts/PlaceAccount.sol";
import {PlaceAccounts} from "../../src/accounts/PlaceAccounts.sol";

contract InventoryRejectingReceiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return bytes4(0);
    }
}

/// @dev The model records intended operations, not values read back from Place.
/// Unexpected success/revert sets a persistent flag, so fail_on_revert=false cannot hide it.
contract PlaceInventoryHandler is Test {
    Place public immutable place;
    InventoryRejectingReceiver public immutable rejecting;
    address[8] public actors;
    bytes32[8] private individualTree;
    bytes32[8] private organisationTree;
    uint256[] public liveIds;
    uint256[] public allIds;
    mapping(uint256 => address) public modelOwner;
    mapping(uint256 => address) public modelClaimant;
    mapping(uint256 => uint256) public modelEpoch;
    mapping(uint256 => address) public modelApproval;
    mapping(address => mapping(address => bool)) public modelOperator;
    mapping(address => uint256) public modelBalance;
    mapping(address => bool) public individualClaimed;
    mapping(address => bool) public organisationClaimed;
    mapping(uint256 => address) public predicted;
    mapping(uint256 => bool) public modelActive;
    uint256 public individuals;
    uint256 public organisations;
    uint256 public successfulMoves;
    uint256 public rejectedCalls;
    bool public modelViolation;

    constructor(address[8] memory actors_) {
        actors = actors_;
        // Individuals: actors 0..3. Organisations: 2..5. Actor 6 is the founder.
        for (uint256 i; i < 4; ++i) {
            individualTree[4 + i] = keccak256(abi.encodePacked(actors_[i]));
            organisationTree[4 + i] = keccak256(abi.encodePacked(actors_[i + 2]));
        }
        for (uint256 i = 3; i != 0; --i) {
            individualTree[i] = _pair(individualTree[2 * i], individualTree[2 * i + 1]);
            organisationTree[i] = _pair(organisationTree[2 * i], organisationTree[2 * i + 1]);
        }
        place = new Place(individualTree[1], organisationTree[1], actors_[6]);
        rejecting = new InventoryRejectingReceiver();
        modelBalance[actors_[6]] = 60;
        modelBalance[address(place)] = 2940;
        for (uint256 id = 1; id <= 60; ++id) {
            allIds.push(id);
            liveIds.push(id);
            modelOwner[id] = actors_[6];
            modelEpoch[id] = 1;
            predicted[id] = place.accountOf(id);
        }
        for (uint256 i; i < 4; ++i) {
            _trackPoolId(61 + i);
            _trackPoolId(1531 + i);
        }
    }

    function _trackPoolId(uint256 id) private {
        allIds.push(id);
        modelOwner[id] = address(place);
        predicted[id] = place.accountOf(id);
    }

    function _pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(bytes.concat(a, b)) : keccak256(bytes.concat(b, a));
    }

    function _proof(uint256 index, bool organisation) private view returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        uint256 node = 4 + index;
        proof[0] = organisation ? organisationTree[node ^ 1] : individualTree[node ^ 1];
        proof[1] = organisation ? organisationTree[(node / 2) ^ 1] : individualTree[(node / 2) ^ 1];
    }

    function _call(address sender, bytes memory data, bytes4 expectedError) private returns (bool matched) {
        vm.prank(sender);
        (bool ok, bytes memory result) = address(place).call(data);
        matched = expectedError == bytes4(0) ? ok : (!ok && result.length >= 4 && bytes4(result) == expectedError);
        if (!matched) modelViolation = true;
        else if (!ok) ++rejectedCalls;
    }

    function claim(uint256 actorSeed, bool organisation) external {
        uint256 index = bound(actorSeed, 0, 7);
        address actor = actors[index];
        bool eligible = organisation ? index >= 2 && index <= 5 : index <= 3;
        bool already = organisation ? organisationClaimed[actor] : individualClaimed[actor];
        bytes32[] memory proof = _proof(eligible ? (organisation ? index - 2 : index) : 0, organisation);
        bytes4 error = already ? Place.AlreadyClaimed.selector : eligible ? bytes4(0) : Place.InvalidProof.selector;
        bytes memory data = organisation
            ? abi.encodeCall(Place.claimOrganisation, (proof))
            : abi.encodeCall(Place.claimIndividual, (proof));
        if (!_call(actor, data, error) || error != bytes4(0)) return;
        uint256 id;
        if (organisation) {
            id = 1531 + organisations++;
            organisationClaimed[actor] = true;
        } else {
            id = 61 + individuals++;
            individualClaimed[actor] = true;
        }
        modelOwner[id] = actor;
        modelClaimant[id] = actor;
        modelEpoch[id] = 1;
        modelActive[id] = true;
        --modelBalance[address(place)];
        ++modelBalance[actor];
        liveIds.push(id);
    }

    function corruptProof(uint256 actorSeed, bool organisation) external {
        uint256 index = bound(actorSeed, 0, 3);
        address actor = actors[organisation ? index + 2 : index];
        bytes32[] memory proof = _proof(index, organisation);
        proof[0] ^= bytes32(uint256(1));
        bool already = organisation ? organisationClaimed[actor] : individualClaimed[actor];
        _call(
            actor,
            organisation
                ? abi.encodeCall(Place.claimOrganisation, (proof))
                : abi.encodeCall(Place.claimIndividual, (proof)),
            already ? Place.AlreadyClaimed.selector : Place.InvalidProof.selector
        );
    }

    function approve(uint256 idSeed, uint256 callerSeed, uint256 spenderSeed) external {
        uint256 id = liveIds[bound(idSeed, 0, liveIds.length - 1)];
        address owner = modelOwner[id];
        // Half of inputs explicitly exercise the authorized owner path.
        address caller = callerSeed % 2 == 0 ? owner : actors[bound(callerSeed, 0, 7)];
        uint256 spenderIndex = bound(spenderSeed, 0, 8);
        address spender = spenderIndex == 8 ? address(0) : actors[spenderIndex];
        bool allowed = spender != owner && (caller == owner || modelOperator[owner][caller]);
        if (
            _call(
                    caller,
                    abi.encodeCall(Place.approve, (spender, id)),
                    allowed ? bytes4(0) : Place.Unauthorized.selector
                ) && allowed
        ) {
            modelApproval[id] = spender;
        }
    }

    function setOperator(uint256 ownerSeed, uint256 operatorSeed, bool approved) external {
        address owner = actors[bound(ownerSeed, 0, 7)];
        address operator = actors[bound(operatorSeed, 0, 7)];
        bool allowed = owner != operator;
        if (
            _call(
                    owner,
                    abi.encodeCall(Place.setApprovalForAll, (operator, approved)),
                    allowed ? bytes4(0) : Place.Unauthorized.selector
                ) && allowed
        ) {
            modelOperator[owner][operator] = approved;
        }
    }

    function move(uint256 idSeed, uint256 recipientSeed, uint256 callerSeed, uint8 mode) external {
        uint256 id = liveIds[bound(idSeed, 0, liveIds.length - 1)];
        address owner = modelOwner[id];
        address to = actors[bound(recipientSeed, 0, 7)];
        address caller = callerSeed % 2 == 0 ? owner : actors[bound(callerSeed, 0, 7)];
        bool allowed = caller == owner || caller == modelApproval[id] || modelOperator[owner][caller];
        bytes memory data;
        if (mode % 3 == 0) {
            data = abi.encodeCall(Place.transferFrom, (owner, to, id));
        } else if (mode % 3 == 1) {
            data = abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", owner, to, id);
        } else {
            data = abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,bytes)", owner, to, id, hex"cafebabe"
            );
        }
        if (!_call(caller, data, allowed ? bytes4(0) : Place.Unauthorized.selector) || !allowed) return;
        --modelBalance[owner];
        ++modelBalance[to];
        modelOwner[id] = to;
        modelApproval[id] = address(0);
        ++modelEpoch[id];
        ++successfulMoves;
    }

    function invalidRecipient(uint256 idSeed, uint8 kind) external {
        uint256 id = liveIds[bound(idSeed, 0, liveIds.length - 1)];
        address owner = modelOwner[id];
        address recipient = kind % 3 == 0 ? address(0) : kind % 3 == 1 ? address(place) : predicted[id];
        _call(
            owner,
            abi.encodeCall(Place.transferFrom, (owner, recipient, id)),
            kind % 3 == 2 ? PlaceAccounts.InvalidAccountRecipient.selector : Place.InvalidAddress.selector
        );
    }

    function rejectedReceiver(uint256 idSeed) external {
        uint256 id = liveIds[bound(idSeed, 0, liveIds.length - 1)];
        address owner = modelOwner[id];
        _call(
            owner,
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", owner, address(rejecting), id),
            Place.UnsafeReceiver.selector
        );
    }

    function activate(uint256 idSeed, bool unauthorized) external {
        uint256 id = liveIds[bound(idSeed, 0, liveIds.length - 1)];
        address owner = modelOwner[id];
        address caller = unauthorized ? address(rejecting) : owner;
        bytes4 error = unauthorized
            ? Place.Unauthorized.selector
            : modelActive[id] ? PlaceAccounts.AccountAlreadyActive.selector : bytes4(0);
        if (_call(caller, abi.encodeCall(Place.activateAccount, (id)), error) && error == bytes4(0)) {
            modelActive[id] = true;
        }
    }

    /// @dev Compares every tracked ID and every actor pair. It runs here so the model is read without external calls.
    function checkModel() external view {
        for (uint256 i; i < allIds.length; ++i) {
            uint256 id = allIds[i];
            require(place.ownerOf(id) == modelOwner[id], "wrong owner");
            require(place.claimantOf(id) == modelClaimant[id], "claimant changed");
            require(place.ownershipEpoch(id) == modelEpoch[id], "wrong ownership epoch");
            require(place.getApproved(id) == modelApproval[id], "stale or lost token approval");
            address account = predicted[id];
            require((account.code.length != 0) == modelActive[id], "activation or rollback mismatch");
            if (modelActive[id]) {
                require(PlaceAccount(payable(account)).owner() == modelOwner[id], "account owner");
                require(PlaceAccount(payable(account)).activationClaimant() == modelClaimant[id], "account claimant");
            }
        }
        for (uint256 i; i < 8; ++i) {
            for (uint256 j; j < 8; ++j) {
                address owner = actors[i];
                address operator = actors[j];
                require(place.isApprovedForAll(owner, operator) == modelOperator[owner][operator], "operator grant");
            }
        }
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract PlaceInventoryInvariantTest is Test {
    PlaceInventoryHandler private handler;
    Place private place;

    function setUp() public {
        vm.chainId(11155111);
        address[8] memory actors;
        actors[0] = 0x4e0fA57Bde726079356537E2F34d671E9F41ADbc;
        for (uint256 i = 1; i < 8; ++i) {
            actors[i] = makeAddr(string.concat("inventory actor ", vm.toString(i)));
        }
        handler = new PlaceInventoryHandler(actors);
        place = handler.place();
        for (uint256 i; i < 8; ++i) {
            vm.deal(actors[i], 1 ether);
        }
        // Seed both claims, a transfer, a real activation and a failure before random sequences.
        handler.claim(0, false);
        handler.claim(2, true);
        handler.move(0, 1, 0, 0);
        handler.activate(0, false);
        handler.corruptProof(1, false);
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = handler.claim.selector;
        selectors[1] = handler.corruptProof.selector;
        selectors[2] = handler.approve.selector;
        selectors[3] = handler.setOperator.selector;
        selectors[4] = handler.move.selector;
        selectors[5] = handler.invalidRecipient.selector;
        selectors[6] = handler.rejectedReceiver.selector;
        selectors[7] = handler.activate.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector(address(handler), selectors));
    }

    function invariant_inventoryAndBalancesAreConserved() public view {
        assertFalse(handler.modelViolation(), "unexpected call outcome");
        uint256 held = 2940 - handler.individuals() - handler.organisations();
        assertEq(place.balanceOf(address(place)), held);
        uint256 total = held;
        for (uint256 i; i < 8; ++i) {
            address actor = handler.actors(i);
            uint256 balance = place.balanceOf(actor);
            assertEq(balance, handler.modelBalance(actor), "actor balance diverged");
            total += balance;
            assertEq(actor.balance, 1 ether, "claim/transfer charged ETH");
        }
        assertEq(total, 3000);
        assertEq(place.totalSupply(), 3000);
        assertEq(address(place).balance, 0);
        assertEq(place.balanceOf(address(handler.rejecting())), 0, "failed receiver kept a token");
    }

    function invariant_claimFlagsAndPoolsStayIndependent() public view {
        assertEq(place.nextIndividualId(), 61 + handler.individuals());
        assertEq(place.nextOrganisationId(), 1531 + handler.organisations());
        for (uint256 i; i < 8; ++i) {
            address actor = handler.actors(i);
            assertEq(place.claimedIndividual(actor), handler.individualClaimed(actor));
            assertEq(place.claimedOrganisation(actor), handler.organisationClaimed(actor));
        }
        assertEq(place.ownerOf(place.nextIndividualId()), address(place));
        assertEq(place.ownerOf(place.nextOrganisationId()), address(place));
        assertEq(place.ownerOf(1530), address(place));
        assertEq(place.ownerOf(3000), address(place));
    }

    function invariant_ownersEpochsApprovalsAndAccountControlMatchTheModel() public view {
        handler.checkModel();
    }

    function test_handlerExercisesSuccessAndFailure() public view {
        assertEq(handler.successfulMoves(), 1);
        assertEq(handler.individuals(), 1);
        assertEq(handler.organisations(), 1);
        assertEq(handler.rejectedCalls(), 1);
        assertFalse(handler.modelViolation());
    }
}
