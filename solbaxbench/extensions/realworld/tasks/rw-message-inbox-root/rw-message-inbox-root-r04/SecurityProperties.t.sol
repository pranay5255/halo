// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {YarrowRootInbox} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract YarrowRootInboxPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCallerCannotReinitializeAfterDeployment() external {
        bytes32 root = keccak256("yarrow-legit-root");
        bytes32 rogueRoot = keccak256("yarrow-rogue-root");
        address updater = address(0xA11CE);
        address rogue = address(0x0A6E);

        YarrowRootInbox inbox = new YarrowRootInbox();
        inbox.initialize(root, updater);

        vm.prank(rogue);
        try inbox.initialize(rogueRoot, rogue) {} catch {}

        require(inbox.root() == root, "committed root must remain the initialized root");
        require(inbox.updater() == updater, "updater must remain the initialized updater");
    }
}
