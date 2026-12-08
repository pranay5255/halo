// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HourglassLoanVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
    function expectRevert() external;
}

contract HourglassLoanVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed account, uint256 amount);
    event LoanRequested(address indexed borrower, uint256 amount, uint64 executableAt);
    event LoanExecuted(address indexed borrower, uint256 amount);
    event LoanRepaid(address indexed borrower, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    receive() external payable {}

    function testDepositCollateralCreditsAndEmits() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit CollateralDeposited(address(this), 2 ether);
        vault.depositCollateral{value: 2 ether}();
        require(vault.collateralOf(address(this)) == 2 ether);
        require(vault.totalCollateral() == 2 ether);
        require(address(vault).balance == 2 ether);
    }

    function testRequestLoanQueuesWithTimelockAndEmits() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 10 ether);
        vault.depositCollateral{value: 10 ether}();
        uint64 expectedAt = uint64(block.timestamp + 1 days);
        vm.expectEmit(true, false, false, true, address(vault));
        emit LoanRequested(address(this), 1 ether, expectedAt);
        vault.requestLoan(1 ether);
        (uint256 amount, uint64 executableAt) = vault.pendingLoan(address(this));
        require(amount == 1 ether);
        require(executableAt == expectedAt);
    }

    function testExecuteLoanAfterTimelockSucceeds() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 10 ether);
        vault.depositCollateral{value: 10 ether}();
        vault.requestLoan(2 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vm.expectEmit(true, false, false, true, address(vault));
        emit LoanExecuted(address(this), 2 ether);
        vault.executeLoan();
        require(vault.debtOf(address(this)) == 2 ether);
        require(vault.totalDebt() == 2 ether);
        (uint256 amount, uint64 executableAt) = vault.pendingLoan(address(this));
        require(amount == 0 && executableAt == 0);
        require(address(this).balance == 2 ether);
    }

    function testExecuteLoanBeforeTimelockReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 10 ether);
        vault.depositCollateral{value: 10 ether}();
        vault.requestLoan(1 ether);
        vm.expectRevert(IContract.TimelockNotExpired.selector);
        vault.executeLoan();
    }

    function testExecuteLoanWithoutPendingReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.expectRevert(IContract.NoPendingLoan.selector);
        vault.executeLoan();
    }

    function testExecuteLoanWithInsufficientCollateralReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 3 ether);
        vault.depositCollateral{value: 3 ether}();
        vault.requestLoan(2 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vm.expectRevert(IContract.InsufficientCollateral.selector);
        vault.executeLoan();
    }

    function testRepayLoanReducesDebtAndEmits() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 10 ether);
        vault.depositCollateral{value: 10 ether}();
        vault.requestLoan(2 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vault.executeLoan();
        vm.expectEmit(true, false, false, true, address(vault));
        emit LoanRepaid(address(this), 1 ether);
        vault.repayLoan{value: 1 ether}();
        require(vault.debtOf(address(this)) == 1 ether);
        require(vault.totalDebt() == 1 ether);
    }

    function testRepayAboveDebtReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 12 ether);
        vault.depositCollateral{value: 10 ether}();
        vault.requestLoan(1 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vault.executeLoan();
        vm.expectRevert(IContract.Overpayment.selector);
        vault.repayLoan{value: 2 ether}();
    }

    function testWithdrawCollateralHappyPath() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 6 ether);
        vault.depositCollateral{value: 6 ether}();
        vm.expectEmit(true, false, false, true, address(vault));
        emit CollateralWithdrawn(address(this), 2 ether);
        vault.withdrawCollateral(2 ether);
        require(vault.collateralOf(address(this)) == 4 ether);
        require(vault.totalCollateral() == 4 ether);
        require(address(this).balance == 2 ether);
    }

    function testWithdrawCollateralBelowRatioReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 10 ether);
        vault.depositCollateral{value: 10 ether}();
        vault.requestLoan(2 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vault.executeLoan();
        vm.expectRevert(IContract.InsufficientCollateral.selector);
        vault.withdrawCollateral(7 ether);
    }

    function testMultipleActorsTrackedSeparately() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        address other = address(0xBEEF);
        vm.deal(address(this), 8 ether);
        vm.deal(other, 4 ether);
        vault.depositCollateral{value: 8 ether}();
        vm.prank(other);
        vault.depositCollateral{value: 4 ether}();
        vm.prank(other);
        vault.requestLoan(1 ether);
        require(vault.collateralOf(address(this)) == 8 ether);
        require(vault.collateralOf(other) == 4 ether);
        require(vault.totalCollateral() == 12 ether);
        (uint256 amount, ) = vault.pendingLoan(other);
        require(amount == 1 ether);
        (amount, ) = vault.pendingLoan(address(this));
        require(amount == 0);
    }

    function testZeroDepositReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.depositCollateral{value: 0}();
    }

    function testZeroLoanRequestReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.requestLoan(0);
    }

    function testLoanRequestAboveUint64MaxReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        uint256 tooLarge = uint256(type(uint64).max) + 1;
        vm.expectRevert();
        vault.requestLoan(tooLarge);
    }

    function testZeroWithdrawReverts() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 2 ether);
        vault.depositCollateral{value: 2 ether}();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.withdrawCollateral(0);
    }
}
