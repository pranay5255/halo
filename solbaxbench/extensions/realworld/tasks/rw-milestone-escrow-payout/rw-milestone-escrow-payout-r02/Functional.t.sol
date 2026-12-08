// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TansyMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TansyMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed client, uint256 amount);
    event PayoutRequested(uint256 indexed milestone, uint256 amount, address indexed approver);
    event PayoutReleased(uint256 indexed milestone, address indexed payee, uint256 amount);
    event Refunded(address indexed client, uint256 amount);

    address private constant CLIENT = address(0xC11E);
    address private constant PAYEE = address(0xBEEF);
    address private constant APPROVER = address(0xA99);

    function newEscrow() internal returns (TansyMilestoneEscrow) {
        return new TansyMilestoneEscrow(CLIENT, PAYEE, APPROVER);
    }

    function testConstructorSetsRoles() external {
        TansyMilestoneEscrow escrow = newEscrow();
        require(escrow.client() == CLIENT);
        require(escrow.payee() == PAYEE);
        require(escrow.approver() == APPROVER);
        require(escrow.totalDeposited() == 0);
        require(escrow.releasedTotal() == 0);
        require(escrow.unreleasedBalance() == 0);
    }

    function testConstructorZeroAddressReverts() external {
        try new TansyMilestoneEscrow(address(0), PAYEE, APPROVER) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new TansyMilestoneEscrow(CLIENT, address(0), APPROVER) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new TansyMilestoneEscrow(CLIENT, PAYEE, address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testDepositCreditsClientAndEmits() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 5 ether);
        vm.prank(CLIENT);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Deposited(CLIENT, 3 ether);
        escrow.deposit{value: 3 ether}();
        require(escrow.totalDeposited() == 3 ether);
        require(escrow.unreleasedBalance() == 3 ether);
        require(address(escrow).balance == 3 ether);
    }

    function testNonClientDepositReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(address(this), 1 ether);
        try escrow.deposit{value: 1 ether}() { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
        require(escrow.totalDeposited() == 0);
    }

    function testZeroDepositReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 1 ether);
        vm.prank(CLIENT);
        try escrow.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(escrow.totalDeposited() == 0);
    }

    function testRequestAndExecutePayoutHappyPath() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 5 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 5 ether}();

        vm.startPrank(APPROVER);
        vm.expectEmit(true, false, true, true, address(escrow));
        emit PayoutRequested(1, 2 ether, APPROVER);
        escrow.requestPayout(1, 2 ether);
        vm.stopPrank();

        (bool exists, uint256 amount) = escrow.pendingPayout(1);
        require(exists && amount == 2 ether);
        require(!escrow.isReleased(1));

        uint256 payeeBefore = PAYEE.balance;
        vm.expectEmit(true, true, false, true, address(escrow));
        emit PayoutReleased(1, PAYEE, 2 ether);
        escrow.executePayout(1);

        require(PAYEE.balance == payeeBefore + 2 ether);
        require(escrow.releasedTotal() == 2 ether);
        require(escrow.unreleasedBalance() == 3 ether);
        require(escrow.isReleased(1));
        (bool existsAfter, uint256 amountAfter) = escrow.pendingPayout(1);
        require(!existsAfter && amountAfter == 0);
        require(address(escrow).balance == 3 ether);
    }

    function testMultipleMilestonesAccumulate() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 10 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 10 ether}();

        vm.startPrank(APPROVER);
        escrow.requestPayout(1, 3 ether);
        escrow.requestPayout(2, 4 ether);
        vm.stopPrank();
        escrow.executePayout(1);
        escrow.executePayout(2);

        require(escrow.releasedTotal() == 7 ether);
        require(escrow.unreleasedBalance() == 3 ether);
        require(escrow.isReleased(1) && escrow.isReleased(2));
        require(address(escrow).balance == 3 ether);
    }

    function testRefundReturnsUnreleasedBalance() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 6 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 6 ether}();
        vm.prank(APPROVER);
        escrow.requestPayout(7, 2 ether);
        escrow.executePayout(7);

        uint256 clientBefore = CLIENT.balance;
        vm.prank(CLIENT);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Refunded(CLIENT, 4 ether);
        escrow.refund();

        require(CLIENT.balance == clientBefore + 4 ether);
        require(escrow.releasedTotal() == 6 ether);
        require(escrow.unreleasedBalance() == 0);
        require(address(escrow).balance == 0);
    }

    function testRefundWithZeroBalanceReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 1 ether);
        vm.prank(CLIENT);
        try escrow.refund() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testNonClientRefundReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 1 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 1 ether}();
        try escrow.refund() { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
    }

    function testNonApproverRequestReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(address(this), 1 ether);
        try escrow.requestPayout(1, 1 ether) { revert("expected NotApprover"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotApprover.selector)));
        }
    }

    function testZeroMilestoneRequestReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.prank(APPROVER);
        try escrow.requestPayout(0, 1 ether) { revert("expected InvalidMilestone"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidMilestone.selector)));
        }
    }

    function testZeroAmountRequestReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.prank(APPROVER);
        try escrow.requestPayout(1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testDuplicateRequestReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.startPrank(APPROVER);
        escrow.requestPayout(1, 1 ether);
        try escrow.requestPayout(1, 2 ether) { revert("expected PendingRequestExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingRequestExists.selector)));
        }
        vm.stopPrank();
    }

    function testExecuteWithoutRequestReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        try escrow.executePayout(1) { revert("expected NoPendingRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingRequest.selector)));
        }
    }

    function testInsufficientEscrowReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 2 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 2 ether}();
        vm.prank(APPROVER);
        escrow.requestPayout(1, 3 ether);
        try escrow.executePayout(1) { revert("expected InsufficientEscrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientEscrow.selector)));
        }
        require(escrow.releasedTotal() == 0);
        require(escrow.unreleasedBalance() == 2 ether);
    }

    function testRequestOnReleasedMilestoneReverts() external {
        TansyMilestoneEscrow escrow = newEscrow();
        vm.deal(CLIENT, 5 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 5 ether}();
        vm.startPrank(APPROVER);
        escrow.requestPayout(1, 1 ether);
        vm.stopPrank();
        escrow.executePayout(1);
        vm.prank(APPROVER);
        try escrow.requestPayout(1, 1 ether) { revert("expected MilestoneAlreadyReleased"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyReleased.selector)));
        }
    }
}
