// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "../vendor/forge-std/src/Test.sol";
import {Place} from "../../src/Place.sol";
import {Encoding} from "../../src/collection/Encoding.sol";

/// forge-config: default.fuzz.runs = 1000
contract PlaceEncodingOracleTest is Test {
    function testFuzz_decimalMatchesIndependentOracle(uint256 number) public pure {
        assertEq(Encoding.decimal(number), vm.toString(number));
    }

    function testFuzz_addressMatchesIndependentOracle(address account) public pure {
        assertEq(Encoding.hexAddress(account), vm.toLowercase(vm.toString(account)));
    }

    function testFuzz_base64MatchesIndependentOracle(bytes memory data) public pure {
        assertEq(Encoding.base64(data), vm.toBase64(data));
    }

    function test_encodingEdges() public pure {
        testFuzz_decimalMatchesIndependentOracle(0);
        testFuzz_decimalMatchesIndependentOracle(1);
        testFuzz_decimalMatchesIndependentOracle(9);
        testFuzz_decimalMatchesIndependentOracle(10);
        testFuzz_decimalMatchesIndependentOracle(type(uint256).max);
        testFuzz_addressMatchesIndependentOracle(address(0));
        testFuzz_addressMatchesIndependentOracle(address(type(uint160).max));
        assertEq(Encoding.base64(""), "");
        assertEq(Encoding.base64("f"), "Zg==");
        assertEq(Encoding.base64("fo"), "Zm8=");
        assertEq(Encoding.base64("foo"), "Zm9v");
        assertEq(Encoding.base64(hex"ffffff"), "////");
    }
}

/// forge-config: default.fuzz.runs = 1000
contract PlaceMetadataPropertyTest is Test {
    Place private place;
    address private founder;
    address private member;
    address private buyer;
    bytes private constant PREFIX = "data:application/json;base64,";

    function setUp() public {
        vm.chainId(11155111);
        founder = makeAddr("metadata founder");
        member = 0x4e0fA57Bde726079356537E2F34d671E9F41ADbc;
        buyer = makeAddr("metadata buyer");
        bytes32 root = keccak256(abi.encodePacked(member));
        place = new Place(root, root, founder);
    }

    /// Decode by accumulating six-bit symbols, independently of Encoding's three-byte groups.
    function _decodedURI(uint256 id) private view returns (bytes memory decoded) {
        bytes memory uri = bytes(place.tokenURI(id));
        for (uint256 i; i < PREFIX.length; ++i) {
            assertEq(uri[i], PREFIX[i], "wrong data URI prefix");
        }
        uint256 length = uri.length - PREFIX.length;
        assertEq(length % 4, 0, "base64 quartet length");
        uint256 padding = uri[uri.length - 1] == "=" ? 1 : 0;
        if (uri[uri.length - 2] == "=") ++padding;
        decoded = new bytes(length / 4 * 3 - padding);
        uint256 accumulator;
        uint256 bits;
        uint256 written;
        for (uint256 i = PREFIX.length; i < uri.length - padding; ++i) {
            uint8 c = uint8(uri[i]);
            uint256 value;
            if (c >= 65 && c <= 90) value = c - 65;
            else if (c >= 97 && c <= 122) value = c - 71;
            else if (c >= 48 && c <= 57) value = c + 4;
            else if (c == 43) value = 62;
            else if (c == 47) value = 63;
            else revert("non-base64 character");
            accumulator = (accumulator << 6) | value;
            bits += 6;
            if (bits >= 8) {
                bits -= 8;
                decoded[written++] = bytes1(uint8(accumulator >> bits));
            }
        }
        assertEq(written, decoded.length);
        assertEq(string(uri), string.concat(string(PREFIX), vm.toBase64(decoded)), "noncanonical base64");
    }

    function _check(uint256 id, address holder, address claimant) private view returns (bytes32 receipt) {
        bytes memory decoded = _decodedURI(id);
        receipt = sha256(decoded);
        assertEq(place.receiptOf(id), receipt, "receipt does not cover the downloaded bytes");
        string memory json = string(decoded);
        assertEq(vm.parseJsonUint(json, ".id"), id);
        assertEq(vm.parseJsonUint(json, ".chainId"), block.chainid);
        assertEq(vm.parseJsonAddress(json, ".collection"), address(place));
        assertEq(vm.parseJsonString(json, ".name"), string.concat("place #", vm.toString(id)));
        assertEq(vm.parseJsonUint(json, ".place_value"), 1);
        if (holder == address(0)) assertEq(vm.parseJson(json, ".holder_address"), abi.encode(bytes32(0)));
        else assertEq(vm.parseJsonAddress(json, ".holder_address"), holder);
        if (claimant == address(0)) assertEq(vm.parseJson(json, ".bound_key"), abi.encode(bytes32(0)));
        else assertEq(vm.parseJsonAddress(json, ".bound_key"), claimant);
        assertEq(vm.parseJson(json, ".tile_id"), abi.encode(bytes32(0)));
        assertEq(vm.parseJson(json, ".words"), abi.encode(bytes32(0)));
    }

    // Foundry's chainId cheatcode supports uint64; the decimal oracle above covers uint256.
    function testFuzz_metadataReceiptAndCoordinates(uint256 idSeed, uint64 chainId) public {
        uint256 id = bound(idSeed, 1, 3000);
        vm.chainId(chainId);
        _check(id, id <= 60 ? founder : address(0), address(0));
    }

    function test_metadataAtEveryPoolBoundary() public view {
        _check(1, founder, address(0));
        _check(60, founder, address(0));
        _check(61, address(0), address(0));
        _check(1530, address(0), address(0));
        _check(1531, address(0), address(0));
        _check(3000, address(0), address(0));
    }

    function test_metadataReceiptsFollowBothClaimsAndTransferRoundTrips() public {
        _claimRoundTrip(false);
        _claimRoundTrip(true);
    }

    function _claimRoundTrip(bool organisation) private {
        uint256 id = organisation ? 1531 : 61;
        bytes32 inventory = _check(id, address(0), address(0));
        vm.prank(member);
        if (organisation) place.claimOrganisation(new bytes32[](0));
        else place.claimIndividual(new bytes32[](0));
        bytes32 claimed = _check(id, member, member);
        assertNotEq(inventory, claimed);
        vm.prank(member);
        place.transferFrom(member, buyer, id);
        bytes32 sold = _check(id, buyer, member);
        assertNotEq(sold, claimed);
        vm.prank(buyer);
        place.transferFrom(buyer, member, id);
        assertEq(_check(id, member, member), claimed, "round trip changed receipt bytes");
        assertEq(place.ownershipEpoch(id), 3, "receipt equality must not reset authority epoch");
    }
}
