// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WayfarerMessageRelay} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract Relayer {
    function send(WayfarerMessageRelay relay, uint256 sourceDomain, address contributor, bytes calldata payload) external {
        relay.relayMessage(sourceDomain, contributor, payload);
    }
}

contract WayfarerMessageRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event RelayerUpdated(address indexed account, bool allowed);
    event SourceDomainAdded(uint256 indexed domain);
    event SourceDomainRemoved(uint256 indexed domain);
    event PerAccountCapUpdated(uint256 cap);
    event MessageRelayed(uint256 indexed sourceDomain, address indexed contributor, address indexed relayer, uint256 messageId, bytes payload);

    function testAdminConfiguresRelayerDomainAndCap() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(2);
        address officer = address(0x0FF1);
        require(relay.admin() == address(this));
        require(relay.perAccountCap() == 2);

        vm.expectEmit(true, false, false, true, address(relay));
        emit RelayerUpdated(officer, true);
        relay.setRelayer(officer, true);
        require(relay.isRelayer(officer));

        vm.expectEmit(true, false, false, true, address(relay));
        emit SourceDomainAdded(10);
        relay.addSourceDomain(10);
        require(relay.isSourceDomain(10));

        vm.expectEmit(false, false, false, true, address(relay));
        emit PerAccountCapUpdated(3);
        relay.setPerAccountCap(3);
        require(relay.perAccountCap() == 3);
    }

    function testRelayerRelaysMessageAndCountsIncrement() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(2);
        Relayer officer = new Relayer();
        address contributor = address(0xC0A);
        relay.setRelayer(address(officer), true);
        relay.addSourceDomain(7);

        vm.expectEmit(true, true, true, true, address(relay));
        emit MessageRelayed(7, contributor, address(officer), 1, bytes("hello"));
        officer.send(relay, 7, contributor, bytes("hello"));

        require(relay.contributionCount(contributor) == 1);
        require(relay.messageCount() == 1);
    }

    function testContributionCapIsEnforcedPerAccount() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(2);
        Relayer officer = new Relayer();
        address contributor = address(0xC0B);
        relay.setRelayer(address(officer), true);
        relay.addSourceDomain(8);

        officer.send(relay, 8, contributor, bytes("a"));
        officer.send(relay, 8, contributor, bytes("b"));
        require(relay.contributionCount(contributor) == 2);

        try officer.send(relay, 8, contributor, bytes("c")) { revert("expected CapReached"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapReached.selector)));
        }
        require(relay.messageCount() == 2);
    }

    function testUnconfiguredDomainReverts() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(5);
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer), true);
        try officer.send(relay, 99, address(0xC0C), bytes("x")) { revert("expected DomainNotConfigured"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DomainNotConfigured.selector)));
        }
    }

    function testDuplicateDomainAndZeroCapRevert() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(1);
        relay.addSourceDomain(4);
        try relay.addSourceDomain(4) { revert("expected DomainAlreadyConfigured"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DomainAlreadyConfigured.selector)));
        }
        try relay.setPerAccountCap(0) { revert("expected ZeroCap"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroCap.selector)));
        }
    }

    function testRemovedDomainCannotBeUsed() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(3);
        Relayer officer = new Relayer();
        relay.setRelayer(address(officer), true);
        relay.addSourceDomain(6);
        vm.expectEmit(true, false, false, true, address(relay));
        emit SourceDomainRemoved(6);
        relay.removeSourceDomain(6);
        require(!relay.isSourceDomain(6));
        try officer.send(relay, 6, address(0xC0D), bytes("z")) { revert("expected DomainNotConfigured"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DomainNotConfigured.selector)));
        }
    }

    function testNonAdminConfigurationReverts() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(2);
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try relay.setRelayer(rogue, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(rogue);
        try relay.addSourceDomain(1) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(rogue);
        try relay.setPerAccountCap(9) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
    }
}
