// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianPostRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address who) external;
    function expectRevert(bytes calldata revertData) external;
}

contract MeridianPostRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ADMIN_KEY = 0xA11CE;
    uint256 private constant SIGNER_KEY = 0x51669;
    uint256 private constant OPERATOR_KEY = 0x0FE2A70;

    function _setup() internal returns (MeridianPostRelay relay, address operator) {
        relay = new MeridianPostRelay(vm.addr(ADMIN_KEY), vm.addr(SIGNER_KEY));
        operator = vm.addr(OPERATOR_KEY);
        vm.prank(vm.addr(ADMIN_KEY));
        relay.setSourceDomain(1, true);
        vm.prank(vm.addr(ADMIN_KEY));
        relay.setOperator(operator, true);
    }

    function _sign(
        MeridianPostRelay relay,
        uint256 sourceDomain,
        uint256 nonce,
        bytes memory payload
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(relay), sourceDomain, block.chainid, nonce, payload)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testSameSignedMessageCannotBeRelayedTwice() external {
        (MeridianPostRelay relay, address operator) = _setup();
        bytes memory payload = abi.encodePacked("one time message");
        bytes memory sig = _sign(relay, 1, 0, payload);
        vm.prank(operator);
        relay.relayMessage(1, block.chainid, 0, payload, sig);
        require(relay.nextNonce(1) == 1);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.NonceMismatch.selector));
        relay.relayMessage(1, block.chainid, 0, payload, sig);
        require(relay.nextNonce(1) == 1, "nonce advanced on duplicate");
    }

    function testNonceMustMatchExpectedSequence() external {
        (MeridianPostRelay relay, address operator) = _setup();
        bytes memory payload = abi.encodePacked("future nonce");
        bytes memory sig = _sign(relay, 1, 5, payload);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.NonceMismatch.selector));
        relay.relayMessage(1, block.chainid, 5, payload, sig);
        require(relay.nextNonce(1) == 0, "nonce consumed out of order");
    }
}
