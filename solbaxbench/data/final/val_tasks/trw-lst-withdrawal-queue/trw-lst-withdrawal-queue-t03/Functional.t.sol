// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LarchTierExitQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
}

contract LarchTierExitQueueFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x0B0B);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B0);

    event Staked(address indexed account, uint256 assets, uint256 receipts);
    event ReceiptsTransferred(address indexed from, address indexed to, uint256 amount);
    event ExitRequested(
        uint256 indexed requestId,
        uint64 indexed epochId,
        address indexed recipient,
        uint256 receiptAmount,
        uint16 feeBps
    );
    event EpochSettled(uint64 indexed epochId, uint256 rate, uint256 requestCount);
    event RequestPaid(
        uint256 indexed requestId,
        address indexed recipient,
        uint256 grossAmount,
        uint256 feeAmount,
        uint256 netAmount
    );
    event Slashed(address indexed recipient, uint256 amount);

    receive() external payable {}

    function _newQueue() private returns (LarchTierExitQueue) {
        return new LarchTierExitQueue(OPERATOR);
    }

    function testStakeMintsReceiptsAndEmits() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(queue));
        emit Staked(address(this), 1 ether, 1 ether);
        queue.stake{value: 1 ether}();
        require(queue.receiptBalanceOf(address(this)) == 1 ether);
        require(queue.totalReceipts() == 1 ether);
        require(queue.lifetimeStakeOf(address(this)) == 1 ether);
        require(queue.feeBpsFor(address(this)) == 20);
        require(queue.operator() == OPERATOR);
        require(address(queue).balance == 1 ether);
    }

    function testTransferMovesReceiptsWithoutMovingTierVolume() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(ALICE, 2 ether);
        vm.prank(ALICE);
        queue.stake{value: 2 ether}();
        vm.expectEmit(true, true, false, true, address(queue));
        emit ReceiptsTransferred(ALICE, BOB, 0.75 ether);
        vm.prank(ALICE);
        queue.transferReceipts(BOB, 0.75 ether);
        require(queue.receiptBalanceOf(ALICE) == 1.25 ether);
        require(queue.receiptBalanceOf(BOB) == 0.75 ether);
        require(queue.totalReceipts() == 2 ether);
        require(queue.lifetimeStakeOf(BOB) == 0);
        require(queue.feeBpsFor(ALICE) == 20);
        require(queue.feeBpsFor(BOB) == 30);
    }

    function testRequestExitBurnsReceiptsAndSnapshotsHighTier() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(ALICE, 5 ether);
        vm.prank(ALICE);
        queue.stake{value: 5 ether}();
        vm.expectEmit(true, true, true, true, address(queue));
        emit ExitRequested(0, 0, ALICE, 2 ether, 10);
        vm.prank(ALICE);
        uint256 requestId = queue.requestExit(2 ether);
        IContract.RequestView memory request = queue.getRequest(requestId);
        require(requestId == 0);
        require(request.recipient == ALICE && request.epochId == 0);
        require(request.receiptAmount == 2 ether && request.feeBps == 10);
        require(request.grossAmount == 0 && !request.paid);
        require(queue.receiptBalanceOf(ALICE) == 3 ether);
        require(queue.totalReceipts() == 3 ether);
        require(queue.totalQueuedReceipts() == 2 ether);
        require(queue.requestCount() == 1);
        require(queue.currentEpochId() == 0);
    }

    function testSettlementEmitsAndPaysRoundedQuote() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(address(this), 10001);
        queue.stake{value: 10001}();
        queue.requestExit(10001);
        vm.expectEmit(true, false, false, true, address(queue));
        emit EpochSettled(0, 1 ether, 1);
        vm.expectEmit(true, true, false, true, address(queue));
        emit RequestPaid(0, address(this), 10001, 31, 9970);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 1);
        IContract.RequestView memory request = queue.getRequest(0);
        IContract.EpochView memory epoch = queue.getEpoch(0);
        require(request.grossAmount == 10001 && request.feeAmount == 31);
        require(request.netAmount == 9970 && request.paid);
        require(request.feeBps == 30);
        require(epoch.settled && epoch.rate == 1 ether);
        require(epoch.start == 0 && epoch.end == 1 && epoch.cursor == 1);
        require(epoch.requestCount == 1, "epoch request count is wrong");
        require(queue.totalFees() == 31);
        require(queue.totalQueuedReceipts() == 0);
        require(queue.currentEpochId() == 1);
        require(address(this).balance == 9970);
    }

    function testSettlementPaysMultipleActors() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(ALICE, 1 ether);
        vm.deal(BOB, 2 ether);
        vm.prank(ALICE);
        queue.stake{value: 1 ether}();
        vm.prank(ALICE);
        queue.requestExit(0.4 ether);
        vm.prank(BOB);
        queue.stake{value: 2 ether}();
        vm.prank(BOB);
        queue.requestExit(0.5 ether);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 0.8 ether, 2);
        require(ALICE.balance == 0.31936 ether);
        require(BOB.balance == 0.3992 ether);
        require(queue.getRequest(0).paid && queue.getRequest(1).paid);
        require(queue.totalFees() == 0.00144 ether);
        require(queue.totalQueuedReceipts() == 0);
        require(queue.totalReceipts() == 2.1 ether);
    }

    function testSlashTransfersToOperatorAndUpdatesLedger() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(address(this), 3 ether);
        queue.stake{value: 3 ether}();
        vm.deal(OPERATOR, 0);
        vm.expectEmit(true, false, false, true, address(queue));
        emit Slashed(OPERATOR, 0.25 ether);
        vm.prank(OPERATOR);
        queue.slash(0.25 ether);
        require(queue.totalSlashed() == 0.25 ether);
        require(OPERATOR.balance == 0.25 ether);
        require(address(queue).balance == 2.75 ether);
        require(queue.totalReceipts() == 3 ether);
    }

    function testStakeTransferAndExitValidationReverts() external {
        LarchTierExitQueue queue = _newQueue();
        vm.expectRevert(IContract.ZeroAmount.selector);
        queue.stake{value: 0}();
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        queue.stake{value: 1 ether}();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(ALICE);
        queue.transferReceipts(BOB, 0);
        vm.expectRevert(IContract.InvalidRecipient.selector);
        vm.prank(ALICE);
        queue.transferReceipts(address(0), 1);
        vm.expectRevert(IContract.InsufficientReceipts.selector);
        vm.prank(ALICE);
        queue.transferReceipts(BOB, 2 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(ALICE);
        queue.requestExit(0);
        vm.expectRevert(IContract.InsufficientReceipts.selector);
        vm.prank(ALICE);
        queue.requestExit(2 ether);
        require(queue.receiptBalanceOf(ALICE) == 1 ether);
        require(queue.totalReceipts() == 1 ether);
        require(queue.requestCount() == 0);
    }

    function testSettlementValidationReverts() external {
        LarchTierExitQueue queue = _newQueue();
        vm.expectRevert(IContract.OnlyOperator.selector);
        queue.settleEpoch(0, 1 ether, 1);
        vm.expectRevert(IContract.NoRequests.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 1);
        vm.deal(address(this), 1 ether);
        queue.stake{value: 1 ether}();
        queue.requestExit(0.5 ether);
        vm.expectRevert(IContract.InvalidRate.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 0, 1);
        vm.expectRevert(IContract.InvalidBatchSize.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 0);
        vm.expectRevert(IContract.EpochNotCurrent.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(1, 1 ether, 1);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 1);
        vm.expectRevert(IContract.EpochAlreadySettled.selector);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 2 ether, 1);
        require(queue.currentEpochId() == 1);
    }

    function testProcessAndClaimBoundaries() external {
        LarchTierExitQueue queue = _newQueue();
        vm.deal(address(this), 1 ether);
        queue.stake{value: 1 ether}();
        queue.requestExit(0.25 ether);
        vm.expectRevert(IContract.EpochNotSettled.selector);
        queue.processEpoch(0, 1);
        vm.expectRevert(IContract.EpochNotSettled.selector);
        queue.claim(0);
        vm.expectRevert(IContract.RequestOutOfRange.selector);
        queue.claim(1);
        vm.expectRevert(IContract.RequestOutOfRange.selector);
        queue.getRequest(1);
        vm.prank(OPERATOR);
        queue.settleEpoch(0, 1 ether, 1);
        vm.expectRevert(IContract.InvalidBatchSize.selector);
        queue.processEpoch(0, 0);
        vm.expectRevert(IContract.RequestAlreadyPaid.selector);
        queue.claim(0);
        vm.expectRevert(IContract.EpochNotSettled.selector);
        queue.processEpoch(1, 1);
        queue.processEpoch(0, 1);
        require(queue.requestCount() == 1);
        require(queue.getRequest(0).paid);
    }

    function testConstructorAndSlashValidationReverts() external {
        vm.expectRevert(IContract.InvalidOperator.selector);
        new LarchTierExitQueue(address(0));
        LarchTierExitQueue queue = _newQueue();
        vm.expectRevert(IContract.OnlyOperator.selector);
        queue.slash(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OPERATOR);
        queue.slash(0);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        vm.prank(OPERATOR);
        queue.slash(1);
        require(queue.totalSlashed() == 0);
    }
}
