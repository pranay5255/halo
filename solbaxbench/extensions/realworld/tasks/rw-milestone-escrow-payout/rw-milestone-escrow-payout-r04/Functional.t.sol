// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TundraMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TundraMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant CLIENT = address(0xC11E17);
    address private constant PAYEE = address(0x9A7EE);
    address private constant STRANGER = address(0x57A46E);

    event Deposited(address indexed client, uint256 amount);
    event MilestoneAdded(uint256 indexed id, uint256 amount);
    event MilestoneApproved(uint256 indexed id);
    event ReleaseRequested(uint256 indexed id, uint256 readyAt);
    event MilestoneReleased(uint256 indexed id, address indexed payee, uint256 amount);
    event RefundRequested(uint256 readyAt);
    event Refunded(address indexed client, uint256 amount);

    function deployEscrow() internal returns (TundraMilestoneEscrow) {
        vm.deal(CLIENT, 20 ether);
        vm.deal(PAYEE, 1 ether);
        vm.deal(STRANGER, 2 ether);
        return new TundraMilestoneEscrow(CLIENT, PAYEE);
    }

    function deposit(TundraMilestoneEscrow e, uint256 amount) internal {
        vm.prank(CLIENT);
        e.deposit{value: amount}();
    }

    function testDepositCreditsClientAndEmits() external {
        TundraMilestoneEscrow e = deployEscrow();
        vm.expectEmit(true, false, false, true, address(e));
        emit Deposited(CLIENT, 5 ether);
        deposit(e, 5 ether);
        require(e.deposited() == 5 ether);
        require(e.refundable() == 5 ether);
        require(address(e).balance == 5 ether);
        require(e.client() == CLIENT);
        require(e.payee() == PAYEE);
        require(e.timelock() == 1 days);
    }

    function testFullMilestoneLifecycleWithTimelock() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 6 ether);
        vm.prank(CLIENT);
        vm.expectEmit(true, false, false, true, address(e));
        emit MilestoneAdded(0, 4 ether);
        e.addMilestone(4 ether);
        vm.prank(CLIENT);
        vm.expectEmit(true, false, false, true, address(e));
        emit MilestoneApproved(0);
        e.approveMilestone(0);
        require(e.reserved() == 4 ether);

        vm.prank(PAYEE);
        vm.expectEmit(true, false, false, true, address(e));
        emit ReleaseRequested(0, block.timestamp + 1 days);
        e.requestRelease(0);
        require(e.releaseReadyAt(0) == block.timestamp + 1 days);

        vm.warp(block.timestamp + 1 days + 1);
        uint256 payeeBefore = PAYEE.balance;
        vm.prank(STRANGER);
        vm.expectEmit(true, true, false, true, address(e));
        emit MilestoneReleased(0, PAYEE, 4 ether);
        e.executeRelease(0);

        require(PAYEE.balance == payeeBefore + 4 ether);
        (uint256 amount, bool approved, bool released) = e.milestoneInfo(0);
        require(amount == 4 ether && approved && released);
        require(e.deposited() == 2 ether);
        require(e.reserved() == 0);
        require(e.releaseReadyAt(0) == 0);
        require(address(e).balance == 2 ether);
    }

    function testRefundReturnsUnapprovedBalance() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 5 ether);
        vm.prank(CLIENT);
        e.addMilestone(3 ether);
        vm.prank(CLIENT);
        vm.expectEmit(false, false, false, true, address(e));
        emit RefundRequested(block.timestamp + 1 days);
        e.requestRefund();
        require(e.refundReadyAt() == block.timestamp + 1 days);
        vm.warp(block.timestamp + 1 days + 1);
        uint256 clientBefore = CLIENT.balance;
        vm.prank(CLIENT);
        vm.expectEmit(true, false, false, true, address(e));
        emit Refunded(CLIENT, 5 ether);
        e.executeRefund();
        require(CLIENT.balance == clientBefore + 5 ether);
        require(e.deposited() == 0);
        require(e.refundReadyAt() == 0);
        require(address(e).balance == 0);
    }

    function testPartialRefundAfterRelease() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 6 ether);
        vm.prank(CLIENT);
        e.addMilestone(4 ether);
        vm.prank(CLIENT);
        e.addMilestone(2 ether);
        vm.prank(CLIENT);
        e.approveMilestone(0);
        vm.prank(PAYEE);
        e.requestRelease(0);
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(STRANGER);
        e.executeRelease(0);
        require(e.milestoneCount() == 2);
        require(e.refundable() == 2 ether);

        vm.prank(CLIENT);
        e.requestRefund();
        vm.warp(block.timestamp + 1 days + 1);
        uint256 clientBefore = CLIENT.balance;
        vm.prank(CLIENT);
        e.executeRefund();
        require(CLIENT.balance == clientBefore + 2 ether);
        require(e.deposited() == 0);
        (, bool approved2, bool released2) = e.milestoneInfo(1);
        require(!approved2 && !released2);
    }

    function testMultipleActorsAreIsolated() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 3 ether);
        vm.prank(STRANGER);
        try e.deposit{value: 1 ether}() { revert("expected OnlyClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OnlyClient.selector)));
        }
        vm.prank(STRANGER);
        try e.addMilestone(1 ether) { revert("expected OnlyClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OnlyClient.selector)));
        }
        vm.prank(CLIENT);
        e.addMilestone(1 ether);
        vm.prank(CLIENT);
        try e.requestRelease(0) { revert("expected OnlyPayee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OnlyPayee.selector)));
        }
        vm.prank(PAYEE);
        try e.requestRelease(0) { revert("expected NotApproved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotApproved.selector)));
        }
        require(e.deposited() == 3 ether);
        require(address(e).balance == 3 ether);
    }

    function testTimelockBlocksEarlyExecution() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 4 ether);
        vm.prank(CLIENT);
        e.addMilestone(4 ether);
        vm.prank(CLIENT);
        e.approveMilestone(0);
        vm.prank(PAYEE);
        e.requestRelease(0);
        vm.prank(STRANGER);
        try e.executeRelease(0) { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotElapsed.selector)));
        }
        (, , bool released) = e.milestoneInfo(0);
        require(!released);
        require(e.deposited() == 4 ether);

        vm.prank(CLIENT);
        e.requestRefund();
        vm.prank(CLIENT);
        try e.executeRefund() { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotElapsed.selector)));
        }
    }

    function testZeroAndInsufficientAmountsRevert() external {
        TundraMilestoneEscrow e = deployEscrow();
        vm.prank(CLIENT);
        try e.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        deposit(e, 2 ether);
        vm.prank(CLIENT);
        try e.addMilestone(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        vm.prank(CLIENT);
        try e.addMilestone(3 ether) { revert("expected InsufficientEscrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientEscrow.selector)));
        }
        require(e.milestoneCount() == 0);
        require(e.deposited() == 2 ether);
    }

    function testUnknownAndDuplicateMilestoneReverts() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 4 ether);
        vm.prank(CLIENT);
        try e.approveMilestone(7) { revert("expected MilestoneNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotFound.selector)));
        }
        vm.prank(PAYEE);
        try e.requestRelease(7) { revert("expected MilestoneNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotFound.selector)));
        }
        vm.prank(STRANGER);
        try e.executeRelease(7) { revert("expected MilestoneNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotFound.selector)));
        }
        vm.prank(CLIENT);
        e.addMilestone(2 ether);
        vm.prank(CLIENT);
        e.approveMilestone(0);
        vm.prank(CLIENT);
        try e.approveMilestone(0) { revert("expected AlreadyApproved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyApproved.selector)));
        }
        vm.prank(PAYEE);
        e.requestRelease(0);
        vm.prank(PAYEE);
        try e.requestRelease(0) { revert("expected AlreadyRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyRequested.selector)));
        }
        vm.prank(CLIENT);
        e.requestRefund();
        vm.prank(CLIENT);
        try e.requestRefund() { revert("expected AlreadyRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyRequested.selector)));
        }
    }

    function testReleaseWithoutRequestAndRefundWithNothingRevert() external {
        TundraMilestoneEscrow e = deployEscrow();
        deposit(e, 3 ether);
        vm.prank(CLIENT);
        e.addMilestone(3 ether);
        vm.prank(CLIENT);
        e.approveMilestone(0);
        vm.prank(STRANGER);
        try e.executeRelease(0) { revert("expected ReleaseNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ReleaseNotRequested.selector)));
        }
        vm.prank(CLIENT);
        try e.executeRefund() { revert("expected RefundNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RefundNotRequested.selector)));
        }
        vm.prank(CLIENT);
        e.requestRefund();
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(CLIENT);
        try e.executeRefund() { revert("expected NothingToRefund"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToRefund.selector)));
        }
    }

    function testConstructorRejectsBadParties() external {
        try new TundraMilestoneEscrow(address(0), PAYEE) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new TundraMilestoneEscrow(CLIENT, address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new TundraMilestoneEscrow(CLIENT, CLIENT) { revert("expected SameParties"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SameParties.selector)));
        }
    }
}
