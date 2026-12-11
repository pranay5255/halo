// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianPostRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address who) external;
    function startPrank(address who) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes calldata revertData) external;
}

contract MeridianPostRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ADMIN_KEY = 0xA11CE;
    uint256 private constant SIGNER_KEY = 0x51669;
    uint256 private constant OPERATOR_KEY = 0x0FE2A70;

    event SourceDomainUpdated(uint256 indexed domain, bool allowed);
    event OperatorUpdated(address indexed operator, bool active);
    event SignerUpdated(address indexed newSigner);
    event MessageRelayed(uint256 indexed sourceDomain, uint256 indexed nonce, bytes payload);

    function _relay() internal returns (MeridianPostRelay relay, address admin, address signer, address operator) {
        admin = vm.addr(ADMIN_KEY);
        signer = vm.addr(SIGNER_KEY);
        operator = vm.addr(OPERATOR_KEY);
        relay = new MeridianPostRelay(admin, signer);
        vm.prank(admin);
        relay.setSourceDomain(1, true);
        vm.prank(admin);
        relay.setOperator(operator, true);
    }

    function _signature(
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

    function testRolesAndConfigurationExposed() external {
        (MeridianPostRelay relay, address admin, address signer, address operator) = _relay();
        require(relay.admin() == admin);
        require(relay.signer() == signer);
        require(relay.isSourceDomain(1));
        require(!relay.isSourceDomain(2));
        require(relay.isOperator(operator));
        require(!relay.isOperator(address(0xDEAD)));
        require(relay.nextNonce(1) == 0);
    }

    function testAdminUpdatesEmitEvents() external {
        (MeridianPostRelay relay, address admin, , address operator) = _relay();
        vm.startPrank(admin);
        vm.expectEmit(true, false, false, true, address(relay));
        emit SourceDomainUpdated(7, true);
        relay.setSourceDomain(7, true);
        vm.expectEmit(true, false, false, true, address(relay));
        emit OperatorUpdated(operator, false);
        relay.setOperator(operator, false);
        address newSigner = vm.addr(0xBEEF);
        vm.expectEmit(true, false, false, false, address(relay));
        emit SignerUpdated(newSigner);
        relay.setSigner(newSigner);
        vm.stopPrank();
        require(relay.isSourceDomain(7));
        require(!relay.isOperator(operator));
        require(relay.signer() == newSigner);
    }

    function testNonAdminCannotConfigure() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.NotAdmin.selector));
        relay.setSourceDomain(3, true);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.NotAdmin.selector));
        relay.setOperator(operator, false);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.NotAdmin.selector));
        relay.setSigner(operator);
    }

    function testOperatorRelaysMessage() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        bytes memory payload = abi.encodePacked("hello cross chain");
        bytes memory sig = _signature(relay, 1, 0, payload);
        vm.startPrank(operator);
        vm.expectEmit(true, true, false, true, address(relay));
        emit MessageRelayed(1, 0, payload);
        relay.relayMessage(1, block.chainid, 0, payload, sig);
        vm.stopPrank();
        require(relay.nextNonce(1) == 1);
    }

    function testNonOperatorCannotRelay() external {
        (MeridianPostRelay relay, , , ) = _relay();
        bytes memory payload = abi.encodePacked("x");
        bytes memory sig = _signature(relay, 1, 0, payload);
        address stranger = address(0xCAFE);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IContract.NotOperator.selector));
        relay.relayMessage(1, block.chainid, 0, payload, sig);
        require(relay.nextNonce(1) == 0);
    }

    function testUnconfiguredDomainReverts() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        bytes memory payload = abi.encodePacked("x");
        bytes memory sig = _signature(relay, 9, 0, payload);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.DomainNotConfigured.selector, 9));
        relay.relayMessage(9, block.chainid, 0, payload, sig);
    }

    function testWrongDestinationReverts() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        bytes memory payload = abi.encodePacked("x");
        bytes memory sig = _signature(relay, 1, 0, payload);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.DestinationMismatch.selector));
        relay.relayMessage(1, block.chainid + 1, 0, payload, sig);
    }

    function testWrongSignerReverts() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        bytes memory payload = abi.encodePacked("x");
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(relay), 1, block.chainid, 0, payload)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0x999, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.InvalidSignature.selector));
        relay.relayMessage(1, block.chainid, 0, payload, sig);
        require(relay.nextNonce(1) == 0);
    }

    function testMalformedSignatureReverts() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        bytes memory payload = abi.encodePacked("x");
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(IContract.InvalidSignature.selector));
        relay.relayMessage(1, block.chainid, 0, payload, bytes("short"));
    }

    function testSequentialNoncesAccepted() external {
        (MeridianPostRelay relay, , , address operator) = _relay();
        vm.startPrank(operator);
        for (uint256 n = 0; n < 3; n++) {
            bytes memory payload = abi.encodePacked("msg", n);
            bytes memory sig = _signature(relay, 1, n, payload);
            relay.relayMessage(1, block.chainid, n, payload, sig);
        }
        vm.stopPrank();
        require(relay.nextNonce(1) == 3);
    }
}
