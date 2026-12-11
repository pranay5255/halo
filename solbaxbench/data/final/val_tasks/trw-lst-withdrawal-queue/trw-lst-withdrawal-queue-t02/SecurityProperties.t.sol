// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {HazelwoodExitQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RogueRejector {
    HazelwoodExitQueue private immutable desk;

    constructor(HazelwoodExitQueue desk_) {
        desk = desk_;
    }

    function enter(uint256 amount) external {
        desk.stake{value: amount}();
        desk.requestExit(desk.sharesOf(address(this)));
    }

    receive() external payable {
        revert("no native transfers accepted");
    }
}

contract HazelwoodExitQueuePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function _queueMany(HazelwoodExitQueue desk, uint256 count) private {
        for (uint256 i = 0; i < count; i++) {
            vm.deal(address(this), 1 ether);
            desk.stake{value: 1 ether}();
            desk.requestExit(1e18);
        }
    }

    function testSettlementAdvancesBoundedEntries() external {
        HazelwoodExitQueue desk = new HazelwoodExitQueue();
        _queueMany(desk, 20);
        desk.executeExits(4);
        require(
            desk.queueLength() == 16,
            "a single call must settle at most the requested number of entries"
        );
        desk.executeExits(100);
        require(desk.queueLength() == 0, "remaining entries settle over later calls");
    }

    function testHostileRecipientDoesNotBlockQueue() external {
        HazelwoodExitQueue desk = new HazelwoodExitQueue();
        RogueRejector rogue = new RogueRejector(desk);
        vm.deal(address(rogue), 1 ether);
        rogue.enter(1 ether);
        vm.deal(address(this), 1 ether);
        desk.stake{value: 1 ether}();
        desk.requestExit(1e18);
        desk.executeExits(16);
        require(desk.queueLength() == 0, "the whole queue must settle");
        require(
            desk.claimableOf(address(rogue)) == 1 ether,
            "a failing recipient must have its payout credited for later claim"
        );
        require(address(this).balance == 1 ether, "the other recipient must be paid in full");
    }

    function testSettledPayoutNotRepricedByLaterRate() external {
        HazelwoodExitQueue desk = new HazelwoodExitQueue();
        vm.deal(address(this), 3 ether);
        desk.stake{value: 3 ether}();
        desk.requestExit(1e18);
        desk.requestExit(1e18 + 1);
        desk.settleEpoch(2e18);
        desk.executeExits(1);
        require(
            address(this).balance == 2 ether,
            "first payout must use the rate fixed when it settled"
        );
        desk.settleEpoch(5e17);
        desk.executeExits(1);
        require(
            address(this).balance == 2 ether + 5e17,
            "second payout must use the new rate rounded down, first payout unchanged"
        );
        require(desk.queueLength() == 0, "queue must be drained");
    }
}
