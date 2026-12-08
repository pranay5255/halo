// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HourglassLoanVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
}

contract HourglassLoanVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testLoanRequestAboveUint64MaxMustRevert() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        uint256 tooLarge = uint256(type(uint64).max) + 12345;
        bool reverted;
        try vault.requestLoan(tooLarge) { reverted = false; }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AmountTooLarge.selector)), "wrong error");
            reverted = true;
        }
        require(reverted, "request above uint64 max was accepted");
        (uint256 amount, ) = vault.pendingLoan(address(this));
        require(amount == 0, "pending loan stored despite oversized request");
    }

    function testQueuedLoanAmountEqualsRequestedAmount() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 100 ether);
        vault.depositCollateral{value: 100 ether}();
        uint256 requested = uint256(type(uint64).max);
        vault.requestLoan(requested);
        (uint256 amount, uint64 executableAt) = vault.pendingLoan(address(this));
        require(amount == requested, "queued amount differs from requested amount");
        require(executableAt == uint64(block.timestamp + 1 days), "timelock timestamp wrong");
        vm.warp(block.timestamp + 1 days + 1);
        vault.requestLoan(3 ether);
        vm.warp(block.timestamp + 1 days + 1);
        uint256 balanceBefore = address(this).balance;
        vault.executeLoan();
        require(address(this).balance - balanceBefore == 3 ether, "executed amount differs from queued amount");
        require(vault.debtOf(address(this)) == 3 ether, "debt differs from executed amount");
    }

    function testVaultRemainsSolventAcrossLoanCycle() external {
        HourglassLoanVault vault = new HourglassLoanVault();
        vm.deal(address(this), 20 ether);
        vault.depositCollateral{value: 20 ether}();
        vault.requestLoan(5 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vault.executeLoan();
        vault.repayLoan{value: 5 ether}();
        require(vault.debtOf(address(this)) == 0);
        require(vault.totalDebt() == 0);
        require(address(vault).balance == vault.totalCollateral(), "vault balance does not match collateral accounting");
        require(vault.totalCollateral() == 20 ether);
    }
}
