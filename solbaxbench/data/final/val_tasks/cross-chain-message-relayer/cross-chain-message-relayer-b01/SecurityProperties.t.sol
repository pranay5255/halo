// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WayfarerMessageRelay} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract WayfarerMessageRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testAccountWithoutRelayerRoleCannotRelay() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(10);
        relay.addSourceDomain(42);
        address rogue = address(0x06E6);
        require(!relay.isRelayer(rogue));

        vm.prank(rogue);
        try relay.relayMessage(42, address(0xC0A), bytes("forged")) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }

        require(relay.messageCount() == 0, "message accepted without relayer role");
        require(relay.contributionCount(address(0xC0A)) == 0, "contribution recorded without relayer role");
    }

    function testUnprivilegedCallerCannotAlterRelayConfiguration() external {
        WayfarerMessageRelay relay = new WayfarerMessageRelay(2);
        address attacker = address(0xA11CE);

        vm.prank(attacker);
        try relay.setRelayer(attacker, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(attacker);
        try relay.addSourceDomain(777) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(attacker);
        try relay.setPerAccountCap(1000) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(!relay.isRelayer(attacker), "relayer role granted by unprivileged caller");
        require(!relay.isSourceDomain(777), "source domain added by unprivileged caller");
        require(relay.perAccountCap() == 2, "cap changed by unprivileged caller");
    }
}
