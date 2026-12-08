// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EstuaryReceiptRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract EstuaryReceiptRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x12345;
    event DomainConfigured(uint256 indexed domain, address signer);
    event Requested(bytes32 indexed id, uint256 indexed domain, uint256 nonce, bytes32 payload);
    event Executed(bytes32 indexed id, uint256 indexed domain, bytes32 payload);

    function _relay() private returns (EstuaryReceiptRelay relay) {
        relay = new EstuaryReceiptRelay();
        relay.configure(7, vm.addr(KEY));
    }

    function _sign(EstuaryReceiptRelay relay, bytes32 id, uint256 key) private returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 digest = keccak256(abi.encode(block.chainid, address(relay), id));
        return vm.sign(key, keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)));
    }

    function testConfigurationAndOwner() external {
        EstuaryReceiptRelay relay = new EstuaryReceiptRelay();
        require(relay.owner() == address(this));
        address signer = vm.addr(KEY);
        vm.expectEmit(true, false, false, true, address(relay));
        emit DomainConfigured(7, signer);
        relay.configure(7, signer);
        require(relay.signerOf(7) == signer);
        relay.configure(7, address(0));
        require(relay.signerOf(7) == address(0));
    }

    function testRequestAndExecuteByDifferentActors() external {
        EstuaryReceiptRelay relay = _relay();
        bytes32 payload = keccak256("message");
        bytes32 expected = keccak256(abi.encode(uint256(7), uint256(4), payload));
        vm.expectEmit(true, true, false, true, address(relay));
        emit Requested(expected, 7, 4, payload);
        vm.prank(address(0xA11CE));
        bytes32 id = relay.request(7, 4, payload);
        require(id == expected);
        (uint256 domain, bytes32 stored, uint8 status) = relay.requestInfo(id);
        require(domain == 7 && stored == payload && status == 1);
        (uint8 v, bytes32 r, bytes32 s) = _sign(relay, id, KEY);
        vm.expectEmit(true, true, false, true, address(relay));
        emit Executed(id, 7, payload);
        vm.prank(address(0xB0B));
        relay.execute(id, v, r, s);
        (, , status) = relay.requestInfo(id);
        require(status == 2 && relay.lastPayload(7) == payload && relay.executionCount(7) == 1);
    }

    function testMultipleDomainsAndNonces() external {
        EstuaryReceiptRelay relay = _relay();
        relay.configure(8, vm.addr(KEY));
        bytes32 first = relay.request(7, 0, bytes32(uint256(1)));
        bytes32 second = relay.request(7, 1, bytes32(uint256(2)));
        bytes32 third = relay.request(8, 0, bytes32(uint256(3)));
        (uint8 v, bytes32 r, bytes32 s) = _sign(relay, first, KEY);
        relay.execute(first, v, r, s);
        (v, r, s) = _sign(relay, second, KEY);
        relay.execute(second, v, r, s);
        (v, r, s) = _sign(relay, third, KEY);
        relay.execute(third, v, r, s);
        require(relay.executionCount(7) == 2 && relay.executionCount(8) == 1);
        require(relay.lastPayload(7) == bytes32(uint256(2)) && relay.lastPayload(8) == bytes32(uint256(3)));
    }

    function testUnauthorizedConfiguration() external {
        EstuaryReceiptRelay relay = _relay();
        vm.prank(address(0xB0B));
        vm.expectRevert(IContract.Unauthorized.selector);
        relay.configure(7, address(0));
        require(relay.signerOf(7) == vm.addr(KEY));
    }

    function testDisabledDomainAndDuplicateRequest() external {
        EstuaryReceiptRelay relay = _relay();
        vm.expectRevert(IContract.DisabledDomain.selector);
        relay.request(8, 1, bytes32(0));
        bytes32 id = relay.request(7, 1, bytes32(uint256(1)));
        bytes32 second = relay.request(7, 1, bytes32(uint256(2)));
        require(second != id, "distinct payloads must be recorded under distinct ids");
        (, bytes32 secondPayload, uint8 secondStatus) = relay.requestInfo(second);
        require(secondPayload == bytes32(uint256(2)) && secondStatus == 1);
        vm.expectRevert(IContract.NonceUsed.selector);
        relay.request(7, 1, bytes32(uint256(1)));
        relay.configure(7, address(0));
        vm.expectRevert(IContract.DisabledDomain.selector);
        relay.execute(id, 27, bytes32(0), bytes32(0));
        (, , uint8 status) = relay.requestInfo(id);
        require(status == 1);
    }

    function testUnauthenticatedRequestCannotDenyAuthorizedDelivery() external {
        EstuaryReceiptRelay relay = _relay();
        bytes32 authorized = keccak256("authorized-payload");
        bytes32 junk = keccak256("junk-payload");
        bytes32 junkId = relay.request(7, 9, junk);
        (uint256 junkDomain, bytes32 junkPayload, uint8 junkStatus) = relay.requestInfo(junkId);
        require(junkDomain == 7 && junkPayload == junk && junkStatus == 1);
        bytes32 id = relay.request(7, 9, authorized);
        require(id != junkId, "the authorized message must get its own record");
        (uint8 v, bytes32 r, bytes32 s) = _sign(relay, id, KEY);
        relay.execute(id, v, r, s);
        require(relay.lastPayload(7) == authorized, "authorized payload must be recorded");
        require(relay.executionCount(7) == 1);
        (, , uint8 status) = relay.requestInfo(id);
        require(status == 2);
        vm.expectRevert(IContract.NonceUsed.selector);
        relay.execute(junkId, v, r, s);
    }

    function testUnknownAndCompletedStatus() external {
        EstuaryReceiptRelay relay = _relay();
        bytes32 unknown = bytes32(uint256(99));
        (uint256 domain, bytes32 payload, uint8 status) = relay.requestInfo(unknown);
        require(domain == 0 && payload == bytes32(0) && status == 0);
        vm.expectRevert(IContract.BadStatus.selector);
        relay.execute(unknown, 27, bytes32(0), bytes32(0));
        bytes32 id = relay.request(7, 5, bytes32(uint256(9)));
        (uint8 v, bytes32 r, bytes32 s) = _sign(relay, id, KEY);
        relay.execute(id, v, r, s);
        vm.expectRevert(IContract.BadStatus.selector);
        relay.execute(id, v, r, s);
        vm.expectRevert(IContract.NonceUsed.selector);
        relay.request(7, 5, bytes32(uint256(9)));
    }

    function testInvalidAuthorizationAndSignerChange() external {
        EstuaryReceiptRelay relay = _relay();
        bytes32 id = relay.request(7, 2, bytes32(uint256(8)));
        (uint8 v, bytes32 r, bytes32 s) = _sign(relay, id, KEY);
        vm.expectRevert(IContract.InvalidSignature.selector);
        relay.execute(id, 0, r, s);
        relay.configure(7, vm.addr(0x6789));
        vm.expectRevert(IContract.InvalidSignature.selector);
        relay.execute(id, v, r, s);
        (, , uint8 status) = relay.requestInfo(id);
        require(status == 1 && relay.executionCount(7) == 0);
        (v, r, s) = _sign(relay, id, 0x6789);
        relay.execute(id, v, r, s);
        require(relay.executionCount(7) == 1);
    }
}
