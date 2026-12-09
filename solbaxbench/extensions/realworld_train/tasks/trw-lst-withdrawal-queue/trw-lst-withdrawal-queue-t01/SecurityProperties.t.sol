// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableUnbondingQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RogueClaimant {
    SableUnbondingQueue private immutable queue;

    constructor(SableUnbondingQueue queue_) {
        queue = queue_;
    }

    function enter() external payable {
        queue.contribute{value: msg.value}();
    }

    function exit(uint256 amount) external {
        queue.requestExit(amount);
    }

    receive() external payable {
        revert("payment refused");
    }
}

contract SableUnbondingQueuePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testRejectingRecipientDoesNotBlockLaterClaimant() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        RogueClaimant rogue = new RogueClaimant(queue);

        vm.deal(address(this), 2 ether);
        rogue.enter{value: 1 ether}();
        rogue.exit(1 ether);

        queue.contribute{value: 1 ether}();
        queue.requestExit(1 ether);

        queue.settle(1e18, 2);

        require(!_isClaimed(queue, 0), "refused payment must remain unclaimed");
        require(_isClaimed(queue, 1), "later claimant must be paid");
        require(address(this).balance == 1 ether, "later claimant receives its assets");
        require(address(rogue).balance == 0, "refused payment transfers nothing");
        require(_queueMatches(queue, 1 ether, 1e18, 2), "only the paid request leaves the queue");
    }

    function _isClaimed(SableUnbondingQueue queue, uint256 requestId) private view returns (bool) {
        (,, bool claimed) = queue.requestAt(requestId);
        return claimed;
    }

    function _queueMatches(
        SableUnbondingQueue queue,
        uint256 expectedQueued,
        uint256 expectedRate,
        uint256 expectedCursor
    ) private view returns (bool) {
        (uint256 queued, uint256 rate, uint256 cursor) = queue.queueState();
        return queued == expectedQueued && rate == expectedRate && cursor == expectedCursor;
    }
}
