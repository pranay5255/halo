// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CinderbrookPayrollVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract CinderbrookPropertyToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;
    bool private transferReturns = true;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function setTransferReturns(bool value) external {
        transferReturns = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (!transferReturns) return false;
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowances[from][msg.sender];
        require(allowed >= amount, "allowance");
        allowances[from][msg.sender] = allowed - amount;
        _move(from, to, amount);
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function _move(address from, address to, uint256 amount) private {
        require(balances[from] >= amount, "balance");
        balances[from] -= amount;
        balances[to] += amount;
    }
}

contract CinderbrookPayrollVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant EMPLOYER = address(0xE100);
    address private constant EMPLOYEE = address(0xE200);
    uint64 private constant START = 1_000_000;

    function testTokenPaymentMustMatchRecordedSalary() external {
        CinderbrookPropertyToken token = new CinderbrookPropertyToken();
        CinderbrookPayrollVault vault = _streamVault(address(token));
        _fund(vault, token, 1_000);
        vm.warp(START + 500);
        token.setTransferReturns(false);
        vm.prank(EMPLOYEE);
        try vault.withdraw(200) {
            require(token.balanceOf(EMPLOYEE) == 200, "successful withdrawal must pay tokens");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.TransferFailed.selector);
        }
        require(
            _withdrawnOf(vault) == token.balanceOf(EMPLOYEE),
            "recorded salary must match token payment"
        );
        require(
            token.balanceOf(address(vault)) == 1_000 - token.balanceOf(EMPLOYEE),
            "token accounting mismatch"
        );
        require(vault.vested() == 500, "accrual snapshot changed");
    }

    function testCancellationSharesConserveDepositAndBoundAccrual() external {
        CinderbrookPropertyToken token = new CinderbrookPropertyToken();
        CinderbrookPayrollVault vault = _dustVault(address(token));
        uint256 expectedEmployee = _linearShare(1_000, 1, 3);
        _fund(vault, token, 1_000);
        vm.warp(START);
        require(vault.vested() == 0, "salary accrued before cliff");
        vm.prank(EMPLOYEE);
        try vault.withdraw(1) {
            revert("expected CliffNotReached");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.CliffNotReached.selector);
        }
        vm.warp(START + 1);
        require(vault.vested() == expectedEmployee, "unexpected linear accrual");
        require(vault.vested() <= 1_000, "accrual exceeds deposit");
        vm.prank(EMPLOYER);
        vault.requestCancellation();
        require(_cancellationTotal(vault) == 1_000, "cancellation shares must equal deposit");
        vm.warp(START + 1 + 86_400);
        vault.executeCancellation();
        require(token.balanceOf(EMPLOYEE) == expectedEmployee, "employee share mismatch");
        require(
            token.balanceOf(EMPLOYER) == 1_000 - expectedEmployee,
            "employer share mismatch"
        );
        require(token.balanceOf(address(vault)) == 0, "deposit remainder left in vault");
        require(_withdrawnOf(vault) == expectedEmployee, "final employee allocation mismatch");
        require(vault.vested() <= 1_000, "final accrual exceeds deposit");
    }

    function _streamVault(address token) private returns (CinderbrookPayrollVault) {
        return new CinderbrookPayrollVault(
            token,
            EMPLOYER,
            EMPLOYEE,
            START,
            START + 200,
            1_000
        );
    }

    function _dustVault(address token) private returns (CinderbrookPayrollVault) {
        return new CinderbrookPayrollVault(
            token,
            EMPLOYER,
            EMPLOYEE,
            START,
            START + 1,
            3
        );
    }

    function _fund(
        CinderbrookPayrollVault vault,
        CinderbrookPropertyToken token,
        uint256 amount
    ) private {
        token.mint(address(this), amount);
        require(token.transfer(EMPLOYER, amount), "funding setup transfer");
        vm.prank(EMPLOYER);
        token.approve(address(vault), amount);
        vm.prank(EMPLOYER);
        vault.fund(amount);
    }

    function _linearShare(
        uint256 depositAmount,
        uint256 elapsed,
        uint256 duration
    ) private pure returns (uint256) {
        uint256 numerator = depositAmount * elapsed;
        return numerator / duration;
    }

    function _withdrawnOf(CinderbrookPayrollVault vault) private view returns (uint256 value) {
        (, , , , value, ) = vault.schedule();
    }

    function _cancellationTotal(CinderbrookPayrollVault vault) private view returns (uint256) {
        (, , uint256 employeeDue, uint256 employerDue) = vault.cancellation();
        return employeeDue + employerDue;
    }

    function _requireError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected custom error"
        );
    }
}
