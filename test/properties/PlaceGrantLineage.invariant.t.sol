// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "../vendor/forge-std/src/Test.sol";
import {Place} from "../../src/Place.sol";
import {PlaceAccount} from "../../src/accounts/PlaceAccount.sol";
import {PlaceAccounts} from "../../src/accounts/PlaceAccounts.sol";

/// @dev One foreign token and the wallet bound to it.
contract ForeignSeatWallet {
    address public holder;

    function give(address to) external {
        holder = to;
    }

    function token() external view returns (uint256, address, uint256) {
        return (block.chainid, address(this), 7);
    }

    function ownerOf(uint256 id) external view returns (address) {
        require(id == 7);
        return holder;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }
}

/// @dev Place compares hashes of the current ownership chains. This model instead keeps a clock: moving a seat stamps
/// every wallet under it, and a grant is live only while neither party was stamped after it was given.
/// Parties: 0..2 people (0 is the founder), 3 and 4 the registered and a second wallet of seat 1, 5 and 6 the same for
/// seat 2, 7 the account of seat 3 (created at some point during the run), 8 a wallet of a foreign token.
/// Party i holds place 10 + i throughout. Transfers of it go back to the same party.
contract PlaceGrantLineageHandler is Test {
    struct Grant {
        uint256 time;
        uint256 ownerHolder;
        uint256 spenderHolder;
        uint256 spender;
    }

    uint256 private constant FOREIGN = 8;
    Place public immutable place;
    ForeignSeatWallet private immutable foreign;
    address[9] public parties;
    uint256[4] public seatHolder;
    uint256 private foreignHolder;
    bool private seatThreeActive;
    uint256 private clock = 1;
    uint256[9] private stamped;
    mapping(uint256 => mapping(uint256 => Grant)) private operatorGrants;
    mapping(uint256 => Grant) private tokenGrants;
    uint256 public endedGrantsRejected;
    uint256 public grantsUsed;
    uint256 public cyclesRejected;
    bool public modelViolation;

    constructor() {
        parties[0] = makeAddr("lineage founder");
        parties[1] = makeAddr("lineage one");
        parties[2] = makeAddr("lineage two");
        bytes32 root = keccak256(abi.encodePacked(parties[1]));
        place = new Place(root, root, parties[0]);
        vm.startPrank(parties[0]);
        parties[3] = place.activateAccount(1);
        parties[4] = address(new PlaceAccount(block.chainid, address(place), 1, bytes32(0)));
        parties[5] = place.activateAccount(2);
        parties[6] = address(new PlaceAccount(block.chainid, address(place), 2, bytes32(0)));
        parties[7] = place.accountOf(3);
        foreign = new ForeignSeatWallet();
        foreign.give(parties[0]);
        parties[8] = address(foreign);
        for (uint256 i = 1; i < 9; ++i) {
            place.transferFrom(parties[0], parties[i], 10 + i);
        }
        vm.stopPrank();
    }

    function _seatOf(uint256 party) private pure returns (uint256) {
        return party >= 3 && party <= 7 ? (party - 1) / 2 : 0;
    }

    /// Whether `seat` is somewhere above `party`.
    function _under(uint256 party, uint256 seat) private view returns (bool) {
        while (true) {
            uint256 own = _seatOf(party);
            if (own == 0) return false;
            if (own == seat) return true;
            party = seatHolder[own];
        }
        return false;
    }

    function _untouched(uint256 party, uint256 holderThen, uint256 time) private view returns (bool) {
        if (party != FOREIGN) return stamped[party] < time;
        return foreignHolder == holderThen && stamped[foreignHolder] < time;
    }

    function _live(uint256 owner, uint256 spender, Grant storage grant) private view returns (bool) {
        return grant.time != 0 && _untouched(owner, grant.ownerHolder, grant.time)
            && _untouched(spender, grant.spenderHolder, grant.time);
    }

    /// An account that does not exist yet can hold places and receive grants, but nothing can call from its address.
    function _canCall(uint256 party) private view returns (bool) {
        return party != 7 || seatThreeActive;
    }

    function _call(uint256 sender, bytes memory data, bytes4 error) private returns (bool) {
        vm.prank(parties[sender]);
        (bool ok, bytes memory result) = address(place).call(data);
        if (error == bytes4(0) ? !ok : (ok || bytes4(result) != error)) modelViolation = true;
        return ok;
    }

    function moveSeat(uint256 seatSeed, uint256 toSeed) external {
        uint256 seat = bound(seatSeed, 1, 3);
        uint256 to = bound(toSeed, 0, 7);
        uint256 from = seatHolder[seat];
        if (!_canCall(from)) return;
        bool cycle = _under(to, seat);
        bool ok = _call(
            from,
            abi.encodeCall(Place.transferFrom, (parties[from], parties[to], seat)),
            cycle ? PlaceAccounts.InvalidAccountRecipient.selector : bytes4(0)
        );
        if (cycle) ++cyclesRejected;
        if (!ok) return;
        ++clock;
        for (uint256 i = 3; i < 8; ++i) {
            if (_under(i, seat)) stamped[i] = clock;
        }
        seatHolder[seat] = to;
    }

    function moveForeignToken(uint256 toSeed) external {
        foreignHolder = bound(toSeed, 0, 7);
        foreign.give(parties[foreignHolder]);
    }

    function activateSeatThree() external {
        bool active = seatThreeActive;
        _call(
            seatHolder[3],
            abi.encodeCall(Place.activateAccount, (3)),
            active ? PlaceAccounts.AccountAlreadyActive.selector : bytes4(0)
        );
        seatThreeActive = true;
    }

    function grantOperator(uint256 ownerSeed, uint256 spenderSeed, bool approved) external {
        uint256 owner = bound(ownerSeed, 0, 8);
        uint256 spender = bound(spenderSeed, 0, 8);
        if (!_canCall(owner)) return;
        bytes4 error = owner == spender ? Place.Unauthorized.selector : bytes4(0);
        if (!_call(owner, abi.encodeCall(Place.setApprovalForAll, (parties[spender], approved)), error)) return;
        operatorGrants[owner][spender] =
            approved ? Grant(++clock, foreignHolder, foreignHolder, spender) : Grant(0, 0, 0, 0);
    }

    function grantToken(uint256 ownerSeed, uint256 callerSeed, uint256 spenderSeed) external {
        uint256 owner = bound(ownerSeed, 0, 8);
        uint256 caller = callerSeed % 2 == 0 ? owner : bound(callerSeed, 0, 8);
        uint256 spender = bound(spenderSeed, 0, 8);
        if (!_canCall(caller)) return;
        bool allowed = spender != owner && (caller == owner || _live(owner, caller, operatorGrants[owner][caller]));
        bytes4 error = allowed ? bytes4(0) : Place.Unauthorized.selector;
        if (!_call(caller, abi.encodeCall(Place.approve, (parties[spender], 10 + owner)), error)) return;
        tokenGrants[owner] = Grant(++clock, foreignHolder, foreignHolder, spender);
    }

    /// Any party tries to move another's place. Only a live grant permits it.
    function useGrant(uint256 ownerSeed, uint256 callerSeed) external {
        uint256 owner = bound(ownerSeed, 0, 8);
        uint256 caller = (owner + bound(callerSeed, 1, 8)) % 9;
        if (!_canCall(caller)) return;
        Grant storage byToken = tokenGrants[owner];
        Grant storage byOperator = operatorGrants[owner][caller];
        bool named = byToken.time != 0 && byToken.spender == caller;
        bool allowed = _live(owner, caller, byOperator) || (named && _live(owner, caller, byToken));
        bytes4 error = allowed ? bytes4(0) : Place.Unauthorized.selector;
        bool ok = _call(caller, abi.encodeCall(Place.transferFrom, (parties[owner], parties[owner], 10 + owner)), error);
        if (ok) {
            ++grantsUsed;
            delete tokenGrants[owner];
        } else if (named || byOperator.time != 0) {
            ++endedGrantsRejected;
        }
    }

    function check() external view {
        require(!modelViolation, "unexpected call outcome");
        for (uint256 i; i < 9; ++i) {
            for (uint256 j; j < 9; ++j) {
                require(
                    place.isApprovedForAll(parties[i], parties[j]) == _live(i, j, operatorGrants[i][j]),
                    "operator grant differs from the model"
                );
            }
            Grant storage grant = tokenGrants[i];
            address spender = _live(i, grant.spender, grant) ? parties[grant.spender] : address(0);
            require(place.getApproved(10 + i) == spender, "token grant differs from the model");
            require(place.ownerOf(10 + i) == parties[i], "place left its holder");
        }
        for (uint256 seat = 1; seat < 4; ++seat) {
            require(place.ownerOf(seat) == parties[seatHolder[seat]], "seat holder");
        }
    }
}

/// forge-config: default.invariant.runs = 128
/// forge-config: default.invariant.depth = 64
contract PlaceGrantLineageInvariantTest is Test {
    PlaceGrantLineageHandler private handler;

    function setUp() public {
        vm.chainId(11155111);
        handler = new PlaceGrantLineageHandler();
        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = handler.moveSeat.selector;
        selectors[1] = handler.moveForeignToken.selector;
        selectors[2] = handler.activateSeatThree.selector;
        selectors[3] = handler.grantOperator.selector;
        selectors[4] = handler.grantToken.selector;
        selectors[5] = handler.useGrant.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector(address(handler), selectors));
        // Give every pair a grant, so that a random sequence can end, renew and use them.
        for (uint256 i; i < 9; ++i) {
            for (uint256 j; j < 9; ++j) {
                if (i != j) handler.grantOperator(i, j, true);
            }
            handler.grantToken(i, 0, (i + 1) % 9);
        }
    }

    function invariant_grantsLastExactlyAsLongAsControlOfBothParties() public view {
        handler.check();
    }

    function test_handlerReachesUseEndAndCycle() public {
        handler.useGrant(4, 5); // party 0 for the second wallet of seat 1
        assertEq(handler.grantsUsed(), 1);
        handler.moveSeat(1, 5); // seat 1 under seat 2's account
        handler.moveForeignToken(3);
        handler.useGrant(4, 5);
        handler.useGrant(8, 1);
        assertEq(handler.endedGrantsRejected(), 2);
        handler.moveSeat(2, 4); // would close a loop through the second wallet
        assertEq(handler.cyclesRejected(), 1);
        handler.moveSeat(3, 1);
        handler.activateSeatThree();
        handler.grantOperator(3, 0, true);
        handler.check();
        handler.moveSeat(2, 1); // the parent of seat 1's wallets
        handler.useGrant(3, 6);
        assertEq(handler.endedGrantsRejected(), 3);
        handler.check();
    }
}
