// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableUnbondingQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingClaimant {
    SableUnbondingQueue private immutable queue;
    bool private accepting;

    constructor(SableUnbondingQueue queue_) {
        queue = queue_;
    }

    function enter() external payable {
        queue.contribute{value: msg.value}();
    }

    function exit(uint256 amount) external {
        queue.requestExit(amount);
    }

    function acceptPayments() external {
        accepting = true;
    }

    receive() external payable {
        if (!accepting) revert("payment refused");
    }
}

contract SableUnbondingQueueFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Contributed(address indexed account, uint256 amount, uint256 lifetimeContribution);
    event ExitRequested(address indexed account, uint256 indexed requestId, uint256 receiptAmount);
    event Settled(uint256 rate, uint256 queuedReceiptAmount);
    event Claimed(uint256 indexed requestId, address indexed recipient, uint256 assets);

    receive() external payable {}

    function testContributeEmitsAndAccumulatesToCap() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        vm.deal(address(this), 2 ether);

        vm.expectEmit(true, false, false, true, address(queue));
        emit Contributed(address(this), 1 ether, 1 ether);
        queue.contribute{value: 1 ether}();
        queue.contribute{value: 1 ether}();

        (uint256 lifetime, uint256 receipts) = queue.accountState(address(this));
        require(lifetime == 2 ether, "lifetime contribution");
        require(receipts == 2 ether, "receipt balance");
        require(address(queue).balance == 2 ether, "vault balance");
    }

    function testLifetimeCapStillAppliesAfterExit() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        vm.deal(address(this), 2 ether);
        queue.contribute{value: 2 ether}();
        queue.requestExit(1 ether);

        vm.deal(address(this), 1 ether);
        try queue.contribute{value: 1 ether}() {
            revert("expected ContributionCapExceeded");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.ContributionCapExceeded.selector), "wrong cap error");
        }

        (uint256 lifetime, uint256 receipts) = queue.accountState(address(this));
        require(lifetime == 2 ether, "lifetime must remain at cap");
        require(receipts == 1 ether, "remaining receipts");
        require(address(queue).balance == 2 ether, "failed contribution must not transfer ETH");
    }

    function testZeroAndPostSettlementContributionsRevert() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 1 ether);

        try queue.contribute{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.ZeroAmount.selector), "wrong zero error");
        }

        queue.settle(1e18, 0);
        vm.deal(address(this), 1 ether);
        try queue.contribute{value: 1 ether}() {
            revert("expected EpochSettled");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.EpochSettled.selector), "wrong settled error");
        }
        require(address(queue).balance == 0, "no contribution should settle after closure");
    }

    function testRequestExitValidatesAmountAndRecordsRequest() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        address alice = address(0xA11CE);
        vm.deal(alice, 2 ether);

        vm.prank(alice);
        queue.contribute{value: 2 ether}();

        vm.prank(alice);
        try queue.requestExit(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.ZeroAmount.selector), "wrong zero exit error");
        }

        vm.prank(alice);
        try queue.requestExit(3 ether) {
            revert("expected InsufficientReceipts");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.InsufficientReceipts.selector), "wrong balance error");
        }

        vm.expectEmit(true, true, false, true, address(queue));
        emit ExitRequested(alice, 0, 1 ether);
        vm.prank(alice);
        queue.requestExit(1 ether);

        require(queue.requestCount() == 1, "request count");
        require(_requestMatches(queue, 0, alice, 1 ether), "recorded request");
        require(_receiptBalance(queue, alice) == 1 ether, "unburned receipts");
        require(_queueMatches(queue, 1 ether, 0, 0), "queue before settlement");
    }

    function testMultipleActorsExitInFifoOrder() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 3 ether);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vm.deal(alice, 1 ether);
        vm.deal(bob, 2 ether);
        vm.prank(alice);
        queue.contribute{value: 1 ether}();
        vm.prank(bob);
        queue.contribute{value: 2 ether}();
        vm.prank(alice);
        queue.requestExit(1 ether);
        vm.prank(bob);
        queue.requestExit(2 ether);

        require(queue.requestCount() == 2, "two requests");
        require(_requestMatches(queue, 0, alice, 1 ether), "first request");
        require(_requestMatches(queue, 1, bob, 2 ether), "second request");
        require(_receiptBalance(queue, alice) == 0, "alice receipts burned");
        require(_receiptBalance(queue, bob) == 0, "bob receipts burned");
        require(_queueMatches(queue, 3 ether, 0, 0), "aggregate queued amount");
    }

    function testSettleEmitsAndPaysAtSettledRate() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        vm.deal(address(this), 2 ether);
        queue.contribute{value: 2 ether}();
        queue.requestExit(2 ether);

        vm.expectEmit(false, false, false, true, address(queue));
        emit Settled(9e17, 2 ether);
        vm.expectEmit(true, true, false, true, address(queue));
        emit Claimed(0, address(this), 18 ether / 10);
        queue.settle(9e17, 1);

        require(address(this).balance == 18 ether / 10, "settled assets");
        require(address(queue).balance == 2 ether / 10, "unpaid slash remainder");
        require(_isClaimed(queue, 0), "automatic request marked claimed");
        require(_queueMatches(queue, 0, 9e17, 1), "settled queue state");
    }

    function testManualClaimMayUseAnotherCallerAndLeavesCursor() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 1 ether);
        address caller = address(0xCA11);
        vm.deal(address(this), 1 ether);
        queue.contribute{value: 1 ether}();
        queue.requestExit(1 ether);
        queue.settle(1e18, 0);

        vm.expectEmit(true, true, false, true, address(queue));
        emit Claimed(0, address(this), 1 ether);
        vm.prank(caller);
        queue.claim(0);

        require(address(this).balance == 1 ether, "recipient paid");
        require(_isClaimed(queue, 0), "manual request claimed");
        require(_queueMatches(queue, 0, 1e18, 0), "manual claim leaves cursor");
    }

    function testSettlementRejectsBadCallerRateAndRepeat() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 1 ether);
        address outsider = address(0x0751DE);

        vm.prank(outsider);
        try queue.settle(1e18, 0) {
            revert("expected OnlyOperator");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.OnlyOperator.selector), "wrong operator error");
        }

        try queue.settle(0, 0) {
            revert("expected InvalidRate");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.InvalidRate.selector), "wrong zero rate error");
        }

        try queue.settle(1e18 + 1, 0) {
            revert("expected InvalidRate");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.InvalidRate.selector), "wrong high rate error");
        }

        queue.settle(1e18, 0);
        try queue.settle(1e18, 0) {
            revert("expected AlreadySettled");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.AlreadySettled.selector), "wrong repeat error");
        }
    }

    function testClaimValidatesSettlementIdAndDuplicate() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 1 ether);

        try queue.claim(0) {
            revert("expected NotSettled");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.NotSettled.selector), "wrong unsettled error");
        }

        vm.deal(address(this), 1 ether);
        queue.contribute{value: 1 ether}();
        queue.requestExit(1 ether);
        queue.settle(1e18, 0);

        try queue.claim(1) {
            revert("expected UnknownRequest");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.UnknownRequest.selector), "wrong id error");
        }

        queue.claim(0);
        try queue.claim(0) {
            revert("expected AlreadyClaimed");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.AlreadyClaimed.selector), "wrong duplicate error");
        }
    }

    function testManualTransferFailureLeavesRequestUnclaimed() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 1 ether);
        RejectingClaimant claimant = new RejectingClaimant(queue);
        vm.deal(address(this), 1 ether);
        claimant.enter{value: 1 ether}();
        claimant.exit(1 ether);
        queue.settle(1e18, 0);

        try queue.claim(0) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(_hasSelector(reason, IContract.TransferFailed.selector), "wrong transfer error");
        }
        require(!_isClaimed(queue, 0), "failed payment remains unclaimed");
        require(_queueMatches(queue, 1 ether, 1e18, 0), "failed payment restores queue");

        claimant.acceptPayments();
        queue.claim(0);
        require(address(claimant).balance == 1 ether, "later payment succeeds");
        require(_isClaimed(queue, 0), "later claim recorded");
        require(_queueMatches(queue, 0, 1e18, 0), "paid request leaves queue");
    }

    function testLateExitUsesSettledRateWithoutMovingCursor() external {
        SableUnbondingQueue queue = new SableUnbondingQueue(address(this), 2 ether);
        vm.deal(address(this), 2 ether);
        queue.contribute{value: 2 ether}();
        queue.requestExit(1 ether);
        queue.settle(5e17, 0);
        queue.requestExit(1 ether);

        require(queue.requestCount() == 2, "late request appended");
        queue.claim(1);

        require(address(this).balance == 5e17, "late request uses settled rate");
        require(!_isClaimed(queue, 0), "earlier request remains independent");
        require(_isClaimed(queue, 1), "late request paid");
        require(_queueMatches(queue, 1 ether, 5e17, 0), "late claim state");
    }

    function _hasSelector(bytes memory reason, bytes4 selector) private pure returns (bool) {
        return keccak256(reason) == keccak256(abi.encodeWithSelector(selector));
    }

    function _receiptBalance(SableUnbondingQueue queue, address account) private view returns (uint256) {
        (, uint256 receipts) = queue.accountState(account);
        return receipts;
    }

    function _requestMatches(
        SableUnbondingQueue queue,
        uint256 requestId,
        address recipient,
        uint256 amount
    ) private view returns (bool) {
        (address actualRecipient, uint256 actualAmount, bool claimed) = queue.requestAt(requestId);
        return actualRecipient == recipient && actualAmount == amount && !claimed;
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
