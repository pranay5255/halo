// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EstuaryReceiptRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectRevert(bytes4 selector) external;
}

contract EstuaryReceiptRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x12345;
    uint256 private constant ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function testHighSAuthorizationIsRejected() external {
        EstuaryReceiptRelay relay = new EstuaryReceiptRelay();
        relay.configure(7, vm.addr(KEY));
        bytes32 id = relay.request(7, 42, keccak256("payload"));
        bytes32 digest = keccak256(abi.encode(block.chainid, address(relay), id));
        bytes32 signedDigest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, signedDigest);
        require(uint256(s) <= ORDER / 2 && uint256(s) != 0);
        bytes32 alternateS = bytes32(ORDER - uint256(s));
        uint8 alternateV = v == 27 ? 28 : 27;
        vm.expectRevert(IContract.InvalidSignature.selector);
        relay.execute(id, alternateV, r, alternateS);
        (, , uint8 status) = relay.requestInfo(id);
        require(status == 1 && relay.executionCount(7) == 0);
        relay.execute(id, v, r, s);
        require(relay.executionCount(7) == 1);
    }

    function testUnauthenticatedReservationCannotDenyDelivery() external {
        EstuaryReceiptRelay relay = new EstuaryReceiptRelay();
        relay.configure(7, vm.addr(KEY));
        bytes32 junkPayload = keccak256("junk-payload");
        bytes32 authorizedPayload = keccak256("authorized-payload");

        relay.request(7, 11, junkPayload);
        bytes32 id = relay.request(7, 11, authorizedPayload);
        bytes32 digest = keccak256(abi.encode(block.chainid, address(relay), id));
        bytes32 signedDigest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, signedDigest);

        relay.execute(id, v, r, s);
        require(relay.executionCount(7) == 1, "an unauthenticated request must not deny authorized delivery");
        require(relay.lastPayload(7) == authorizedPayload, "the authorized payload must be recorded");
        (, bytes32 stored, uint8 status) = relay.requestInfo(id);
        require(stored == authorizedPayload && status == 2);
    }
}
