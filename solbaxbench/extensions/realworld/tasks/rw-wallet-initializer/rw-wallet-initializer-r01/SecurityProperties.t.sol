// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CobwebQuorumPurse} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueInitializer {
    CobwebQuorumPurse private immutable purse;

    constructor(CobwebQuorumPurse purse_) {
        purse = purse_;
    }

    function seize(address[] calldata owners, uint256 threshold_, uint256 cap) external {
        purse.initialize(owners, threshold_, cap);
    }

    function tryRelease(address payable to, uint256 amount) external {
        purse.release(to, amount);
    }
}

contract CobwebQuorumPursePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant OWNER = address(0x0AA);

    function testOutsiderCannotReinitialize() external {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        address[] memory owners = new address[](1);
        owners[0] = OWNER;
        vm.prank(OWNER);
        purse.initialize(owners, 1, 5 ether);

        RogueInitializer rogue = new RogueInitializer(purse);
        address[] memory rogueOwners = new address[](1);
        rogueOwners[0] = address(rogue);
        vm.prank(address(rogue));
        try rogue.seize(rogueOwners, 1, 1000 ether) {} catch {}

        require(!purse.isOwner(address(rogue)), "rogue must not become an owner");
        require(purse.isOwner(OWNER), "original owner must remain registered");
        require(purse.getOwners().length == 1, "owner list must be unchanged");
        require(purse.getOwners()[0] == OWNER, "owner list must still hold the original owner");
        require(purse.threshold() == 1, "threshold must be unchanged");
        require(purse.perAccountCap() == 5 ether, "cap must be unchanged");
    }

    function testRogueCannotReleaseFundsAfterSeizeAttempt() external {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        address[] memory owners = new address[](1);
        owners[0] = OWNER;
        vm.prank(OWNER);
        purse.initialize(owners, 1, 5 ether);

        address depositor = address(0xD3001);
        vm.deal(depositor, 5 ether);
        vm.prank(depositor);
        purse.contribute{value: 5 ether}();

        RogueInitializer rogue = new RogueInitializer(purse);
        address[] memory rogueOwners = new address[](1);
        rogueOwners[0] = address(rogue);
        vm.prank(address(rogue));
        try rogue.seize(rogueOwners, 1, 1000 ether) {} catch {}

        uint256 before = address(purse).balance;
        vm.prank(address(rogue));
        try rogue.tryRelease(payable(address(rogue)), 5 ether) {} catch {}

        require(!purse.isOwner(address(rogue)), "rogue must not be an owner");
        require(address(purse).balance == before, "purse funds must remain after the rogue release attempt");
        require(purse.totalReceived() == 5 ether, "recorded total must be unchanged");
    }
}
