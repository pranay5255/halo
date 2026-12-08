// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SorrelRootInbox} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RogueInitializer {
    SorrelRootInbox private immutable inbox;
    bytes32 private immutable rogueRoot;

    constructor(SorrelRootInbox inbox_, bytes32 rogueRoot_) {
        inbox = inbox_;
        rogueRoot = rogueRoot_;
    }

    function attempt() external {
        inbox.initialize(rogueRoot, address(this));
    }
}

contract SorrelRootInboxPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _leaf(address recipient, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(recipient, amount));
    }

    function testRogueInitializeCannotReplaceRootOrUpdater() external {
        address recipient = address(0xB07);
        uint256 amount = 1 ether;
        bytes32 originalRoot = _leaf(recipient, amount);
        address officer = address(0x0FF1CE);
        SorrelRootInbox inbox = new SorrelRootInbox(originalRoot, officer, 10 ether);
        bytes32 rogueRoot = keccak256("rogue root");

        RogueInitializer rogue = new RogueInitializer(inbox, rogueRoot);
        try rogue.attempt() {} catch {}

        require(inbox.root() == originalRoot, "committed root must remain unchanged after a rogue initialize attempt");
        require(inbox.updater() == officer, "updater must remain the original officer");
        require(inbox.messageCount() == 0, "no message may be dispatched by a rogue initialize attempt");
    }

    function testOriginalProofRemainsValidAfterRogueInitializeAttempt() external {
        address recipient = address(0xBEEF);
        uint256 amount = 1 ether;
        bytes32 originalRoot = _leaf(recipient, amount);
        address officer = address(0x0FF1CE);
        SorrelRootInbox inbox = new SorrelRootInbox(originalRoot, officer, 10 ether);
        vm.deal(address(inbox), 5 ether);
        bytes32 rogueRoot = keccak256("rogue root");

        RogueInitializer rogue = new RogueInitializer(inbox, rogueRoot);
        try rogue.attempt() {} catch {}

        bytes32[] memory proof = new bytes32[](0);
        uint256 id = inbox.submit(proof, recipient, amount);
        require(id == 0, "the originally committed root must still prove the message");
        require(inbox.root() == originalRoot, "root must not have moved");
        require(inbox.updater() == officer, "updater must not have moved");
        require(inbox.messageCount() == 1);
        require(inbox.contributed(address(this)) == amount);
        require(recipient.balance == amount);
    }
}
