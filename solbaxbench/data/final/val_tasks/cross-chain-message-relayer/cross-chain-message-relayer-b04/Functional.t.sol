// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianTimelockRelay} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract Relayer {
    function execute(MeridianTimelockRelay relay, uint256 sourceDomain, uint256 nonce, bytes calldata payload) external {
        relay.executeMessage(sourceDomain, nonce, payload);
    }
}

contract MeridianTimelockRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event RelayerUpdated(address indexed relayer);
    event SourceDomainConfigured(uint256 indexed sourceDomain, bool enabled);
    event MessageRequested(bytes32 indexed id, uint256 indexed sourceDomain, uint256 nonce, bytes payload, uint256 unlockAt);
    event MessageExecuted(bytes32 indexed id, uint256 indexed sourceDomain, uint256 nonce, bytes payload, address executor);

    function testRequestMessageStoresPendingUnlockAndEmits() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        relay.setSourceDomain(7, true);
        bytes memory payload = abi.encodePacked("hello-chain");
        bytes32 id = keccak256(abi.encode(uint256(7), uint256(1), payload));
        uint256 before = block.timestamp;
        vm.expectEmit(true, true, false, true, address(relay));
        emit MessageRequested(id, 7, 1, payload, before + relay.timelockDelay());
        bytes32 returned = relay.requestMessage(7, 1, payload);
        require(returned == id);
        require(relay.pendingUnlockAt(id) == before + relay.timelockDelay());
        require(!relay.isExecuted(id));
    }

    function testRelayerExecutesAfterTimelockAndEmits() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer));
        relay.setSourceDomain(3, true);
        bytes memory payload = abi.encodePacked("transfer", uint256(42));
        bytes32 id = keccak256(abi.encode(uint256(3), uint256(9), payload));
        relay.requestMessage(3, 9, payload);
        vm.warp(block.timestamp + relay.timelockDelay());
        vm.expectEmit(true, true, false, true, address(relay));
        emit MessageExecuted(id, 3, 9, payload, address(officer));
        officer.execute(relay, 3, 9, payload);
        require(relay.isExecuted(id));
        require(relay.pendingUnlockAt(id) == 0);
    }

    function testExecuteBeforeTimelockReverts() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer));
        relay.setSourceDomain(3, true);
        bytes memory payload = abi.encodePacked("early");
        relay.requestMessage(3, 1, payload);
        vm.warp(block.timestamp + relay.timelockDelay() - 1);
        try officer.execute(relay, 3, 1, payload) { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotElapsed.selector)));
        }
        require(!relay.isExecuted(keccak256(abi.encode(uint256(3), uint256(1), payload))));
    }

    function testUnknownSourceDomainRevertsOnRequestAndExecute() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer));
        bytes memory payload = abi.encodePacked("x");
        try relay.requestMessage(99, 1, payload) { revert("expected UnknownSourceDomain"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownSourceDomain.selector)));
        }
        try officer.execute(relay, 99, 1, payload) { revert("expected UnknownSourceDomain"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownSourceDomain.selector)));
        }
    }

    function testDuplicateRequestAndDoubleExecutionRevert() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer));
        relay.setSourceDomain(5, true);
        bytes memory payload = abi.encodePacked("once");
        relay.requestMessage(5, 2, payload);
        try relay.requestMessage(5, 2, payload) { revert("expected MessageAlreadyRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MessageAlreadyRequested.selector)));
        }
        vm.warp(block.timestamp + relay.timelockDelay());
        officer.execute(relay, 5, 2, payload);
        try officer.execute(relay, 5, 2, payload) { revert("expected MessageAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MessageAlreadyExecuted.selector)));
        }
        try relay.requestMessage(5, 2, payload) { revert("expected MessageAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MessageAlreadyExecuted.selector)));
        }
    }

    function testExecuteWithoutRequestReverts() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer));
        relay.setSourceDomain(5, true);
        bytes memory payload = abi.encodePacked("ghost");
        try officer.execute(relay, 5, 77, payload) { revert("expected MessageNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MessageNotRequested.selector)));
        }
    }

    function testAdminConfiguresRolesAndDomainsWithEvents() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        address officer = address(0x0FF1);
        require(relay.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(relay));
        emit RelayerUpdated(officer);
        relay.setRelayer(officer);
        require(relay.relayer() == officer);
        vm.expectEmit(true, false, false, true, address(relay));
        emit SourceDomainConfigured(11, true);
        relay.setSourceDomain(11, true);
        require(relay.isSourceDomain(11));
        require(!relay.isSourceDomain(12));
        require(relay.timelockDelay() == 1 days);
    }

    function testNonAdminCannotConfigureRolesOrDomains() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try relay.setRelayer(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(rogue);
        try relay.setSourceDomain(4, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(relay.relayer() != rogue);
        require(!relay.isSourceDomain(4));
    }
}
