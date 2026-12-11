// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianMilestoneRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract AttestorHelper {
    function record(MeridianMilestoneRelay relay, bytes32 milestoneId) external {
        relay.recordMilestone(milestoneId);
    }
}

contract MeridianMilestoneRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SourceDomainUpdated(uint32 indexed domain, bool enabled);
    event AttestorUpdated(address indexed attestor);
    event Deposited(address indexed from, uint256 amount);
    event MessageAccepted(uint32 indexed sourceDomain, bytes32 indexed milestoneId, address indexed recipient, uint256 amount, uint256 nonce);
    event MilestoneRecorded(bytes32 indexed milestoneId, address indexed attestor);
    event Released(bytes32 indexed milestoneId, address indexed recipient, uint256 amount);

    function testDepositAccumulatesEthAndEmits() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(relay));
        emit Deposited(address(this), 3 ether);
        relay.deposit{value: 3 ether}();
        require(relay.escrowBalance() == 3 ether);
        require(address(relay).balance == 3 ether);
    }

    function testAdminConfiguresDomainAndAttestor() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        address officer = address(0x0FF1);
        require(relay.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(relay));
        emit SourceDomainUpdated(1, true);
        relay.setSourceDomain(1, true);
        require(relay.isSourceDomainEnabled(1));
        vm.expectEmit(true, false, false, true, address(relay));
        emit AttestorUpdated(officer);
        relay.setAttestor(officer);
        require(relay.attestor() == officer);
    }

    function testRelayMessageFromEnabledDomain() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        relay.setSourceDomain(7, true);
        bytes32 milestone = keccak256("milestone-1");
        address recipient = address(0x9A1);
        vm.expectEmit(true, true, true, true, address(relay));
        emit MessageAccepted(7, milestone, recipient, 1 ether, 42);
        relay.relayMessage(7, milestone, recipient, 1 ether, 42);
        require(relay.isNonceUsed(42));
    }

    function testAttestorRecordsMilestoneAndReleasePaysOut() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        AttestorHelper officer = new AttestorHelper();
        address payable payee = payable(address(0x9A1));
        bytes32 milestone = keccak256("milestone-2");
        vm.deal(address(this), 5 ether);
        relay.deposit{value: 4 ether}();
        relay.setAttestor(address(officer));
        vm.expectEmit(true, false, false, true, address(relay));
        emit MilestoneRecorded(milestone, address(officer));
        officer.record(relay, milestone);
        require(relay.isMilestoneMet(milestone));
        vm.expectEmit(true, true, false, true, address(relay));
        emit Released(milestone, payee, 2 ether);
        relay.releaseMilestone(milestone, payee, 2 ether);
        require(payee.balance == 2 ether);
        require(relay.escrowBalance() == 2 ether);
        require(!relay.isMilestoneMet(milestone));
    }

    function testRelayFromDisabledDomainReverts() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        try relay.relayMessage(9, keccak256("m"), address(0x9A1), 1 ether, 1) { revert("expected DomainNotEnabled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DomainNotEnabled.selector)));
        }
    }

    function testDuplicateNonceReverts() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        relay.setSourceDomain(1, true);
        relay.relayMessage(1, keccak256("a"), address(0x9A1), 1 ether, 5);
        try relay.relayMessage(1, keccak256("b"), address(0x9A1), 1 ether, 5) { revert("expected DuplicateNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DuplicateNonce.selector)));
        }
    }

    function testZeroDepositReverts() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        vm.deal(address(this), 1 ether);
        try relay.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(relay.escrowBalance() == 0);
    }

    function testNonAdminCannotConfigureRoles() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try relay.setSourceDomain(1, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(!relay.isSourceDomainEnabled(1));
    }

    function testReleaseWithoutMilestoneReverts() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        vm.deal(address(this), 2 ether);
        relay.deposit{value: 2 ether}();
        try relay.releaseMilestone(keccak256("m"), payable(address(0x9A1)), 1 ether) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
        require(relay.escrowBalance() == 2 ether);
    }

    function testReleaseAboveBalanceReverts() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        AttestorHelper officer = new AttestorHelper();
        bytes32 milestone = keccak256("m3");
        vm.deal(address(this), 2 ether);
        relay.deposit{value: 1 ether}();
        relay.setAttestor(address(officer));
        officer.record(relay, milestone);
        try relay.releaseMilestone(milestone, payable(address(0x9A1)), 2 ether) { revert("expected InsufficientFunds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientFunds.selector)));
        }
        require(relay.escrowBalance() == 1 ether);
    }
}
