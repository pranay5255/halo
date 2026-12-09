// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LarchTierExitQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 revertData) external;
}

contract RevertingRecipientHelper {
    LarchTierExitQueue private immutable exitQueue;

    constructor(LarchTierExitQueue exitQueue_) {
        exitQueue = exitQueue_;
    }

    function enter() external payable {
        exitQueue.stake{value: msg.value}();
        exitQueue.requestExit(msg.value);
    }

    receive() external payable {
        revert("native payment refused");
    }
}

contract LarchTierExitQueuePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x0B0B);

    receive() external payable {}

    function _stageHonestRequests(LarchTierExitQueue queue) private {
        for (uint256 index = 0; index < 3; ++index) {
            queue.requestExit(1 ether);
        }
    }

    function _expectedTieredNet() private pure returns (uint256) {
        uint256 scaledAmount = uint256(10003) * 0.5 ether;
        uint256 scale = 1e18;
        uint256 gross = scaledAmount / scale;
        uint256 denominator = 10000;
        uint256 scaledFee = gross * 30 + denominator - 1;
        uint256 fee = scaledFee / denominator;
        return gross - fee;
    }

    function testRefusedPayoutDoesNotBlockBoundedSettlement() external {
        LarchTierExitQueue queue = new LarchTierExitQueue(OPERATOR);
        RevertingRecipientHelper helper = new RevertingRecipientHelper(queue);
        vm.deal(address(helper), 1 ether);
        helper.enter{value: 1 ether}();
        vm.deal(address(this), 3 ether);
        queue.stake{value: 3 ether}();
        _stageHonestRequests(queue);

        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 1);
        IContract.EpochView memory epoch = queue.getEpoch(0);
        require(epoch.settled && epoch.cursor == 1 && epoch.end == 4, "batch limit was not respected");
        require(!queue.getRequest(0).paid, "refused payment must remain unpaid");
        require(!queue.getRequest(1).paid, "second request must wait for the next batch");

        queue.processEpoch(0, 3);
        epoch = queue.getEpoch(0);
        require(epoch.cursor == 4, "later requests did not make progress");
        require(!queue.getRequest(0).paid, "deferred request changed state");
        require(queue.getRequest(1).paid, "first later recipient was not paid");
        require(queue.getRequest(2).paid && queue.getRequest(3).paid, "remaining recipients were not paid");
        require(address(this).balance == 2.994 ether, "later payout amounts are wrong");
        require(queue.totalQueuedReceipts() == 1 ether, "only the deferred receipts remain queued");
        require(queue.totalFees() == 0.006 ether, "only completed payouts may book fees");
    }

    function testPayoutFloorsGrossAndRoundsFeeUpFromSnapshot() external {
        LarchTierExitQueue queue = new LarchTierExitQueue(OPERATOR);
        uint256 expectedNet = _expectedTieredNet();
        vm.deal(address(this), 5 ether + 10003);
        queue.stake{value: 10003}();
        queue.requestExit(10003);
        queue.stake{value: 5 ether}();
        require(queue.feeBpsFor(address(this)) == 10, "current tier did not change");

        vm.prank(OPERATOR);
        queue.settleEpoch(0, 0.5 ether, 1);
        IContract.RequestView memory request = queue.getRequest(0);
        require(expectedNet == 4985, "independent quote is inconsistent");
        require(request.feeBps == 30, "request-time tier was not preserved");
        require(request.grossAmount == 5001, "gross must be rounded down");
        require(request.feeAmount == 16, "fee must be rounded up");
        require(request.netAmount == expectedNet && request.paid, "net payout is inconsistent");
        require(address(this).balance == expectedNet, "paid assets do not match the quote");
        require(queue.totalFees() == 16, "booked fee differs from the quote");
        require(queue.totalQueuedReceipts() == 0, "paid receipts remain queued");
    }

    function testSettledEpochRateAndQuotesRemainFixed() external {
        LarchTierExitQueue queue = new LarchTierExitQueue(OPERATOR);
        vm.deal(address(this), 1 ether);
        queue.stake{value: 1 ether}();
        queue.requestExit(1 ether);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 0.75 ether, 1);

        vm.expectRevert(IContract.EpochAlreadySettled.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 2 ether, 1);
        queue.processEpoch(0, 1);

        IContract.EpochView memory epoch = queue.getEpoch(0);
        IContract.RequestView memory request = queue.getRequest(0);
        require(epoch.settled && epoch.rate == 0.75 ether, "settled rate changed");
        require(epoch.cursor == 1 && epoch.end == 1, "settled range changed");
        require(request.grossAmount == 0.75 ether, "gross quote changed");
        require(request.feeAmount == 0.0015 ether, "fee quote changed");
        require(request.netAmount == 0.7485 ether && request.paid, "net quote changed");
        require(queue.currentEpochId() == 1, "active epoch did not advance exactly once");
    }
}
