// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken, IHookReceiver} from "../src/IContract.sol";
import {TansyHookPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockHookToken is IHookToken {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowance;
    bool public failTransfers;

    function setFailTransfers(bool value) external {
        failTransfers = value;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowance[msg.sender][spender] = amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        uint256 current = _allowance[from][msg.sender];
        if (current != type(uint256).max) {
            _allowance[from][msg.sender] = current - amount;
        }
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        if (failTransfers) return false;
        require(_balances[from] >= amount, "token: insufficient balance");
        _balances[from] -= amount;
        _balances[to] += amount;
        if (from.code.length > 0) {
            try IHookReceiver(from).onTokensReceived(msg.sender, from, to, amount, "") {} catch {}
        }
        if (to.code.length > 0) {
            try IHookReceiver(to).onTokensReceived(msg.sender, from, to, amount, "") {} catch {}
        }
        return true;
    }
}

contract TansyHookPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event WithdrawalRequested(address indexed account, uint256 amount);
    event WithdrawalExecuted(address indexed account, uint256 amount);

    function _fresh() internal returns (MockHookToken token, TansyHookPool pool) {
        token = new MockHookToken();
        pool = new TansyHookPool(token);
    }

    function _depositAs(MockHookToken token, TansyHookPool pool, address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(pool), amount);
        vm.prank(who);
        pool.deposit(amount);
    }

    function testDepositCreditsCallerAndEmits() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        require(address(pool.token()) == address(token));
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Deposited(address(this), 40);
        pool.deposit(40);
        require(pool.balanceOf(address(this)) == 40);
        require(pool.pendingOf(address(this)) == 0);
        require(token.balanceOf(address(pool)) == 40);
        require(token.balanceOf(address(this)) == 60);
    }

    function testDepositZeroAmountReverts() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        try pool.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.balanceOf(address(this)) == 0);
        require(token.balanceOf(address(pool)) == 0);
    }

    function testDepositWhenTokenTransferFailsReverts() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        token.setFailTransfers(true);
        try pool.deposit(10) { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(pool.balanceOf(address(this)) == 0);
        require(token.balanceOf(address(this)) == 100);
    }

    function testRequestWithdrawMovesAmountToPending() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        _depositAs(token, pool, address(this), 100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit WithdrawalRequested(address(this), 30);
        pool.requestWithdraw(30);
        require(pool.balanceOf(address(this)) == 70);
        require(pool.pendingOf(address(this)) == 30);
    }

    function testRequestWithdrawAboveBalanceReverts() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        _depositAs(token, pool, address(this), 50);
        try pool.requestWithdraw(60) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(pool.balanceOf(address(this)) == 50);
        require(pool.pendingOf(address(this)) == 0);
    }

    function testRequestWithdrawZeroAmountReverts() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        _depositAs(token, pool, address(this), 50);
        try pool.requestWithdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.balanceOf(address(this)) == 50);
        require(pool.pendingOf(address(this)) == 0);
    }

    function testExecuteWithdrawPaysPendingAndEmits() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        _depositAs(token, pool, address(this), 100);
        pool.requestWithdraw(40);
        vm.expectEmit(true, false, false, true, address(pool));
        emit WithdrawalExecuted(address(this), 40);
        pool.executeWithdraw();
        require(pool.pendingOf(address(this)) == 0);
        require(pool.balanceOf(address(this)) == 60);
        require(token.balanceOf(address(this)) == 40);
        require(token.balanceOf(address(pool)) == 60);
    }

    function testExecuteWithdrawWithoutPendingReverts() external {
        (, TansyHookPool pool) = _fresh();
        try pool.executeWithdraw() { revert("expected NoPendingWithdrawal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingWithdrawal.selector)));
        }
    }

    function testPendingAccumulatesAcrossRequests() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        _depositAs(token, pool, address(this), 100);
        pool.requestWithdraw(30);
        pool.requestWithdraw(20);
        require(pool.pendingOf(address(this)) == 50);
        require(pool.balanceOf(address(this)) == 50);
        vm.expectEmit(true, false, false, true, address(pool));
        emit WithdrawalExecuted(address(this), 50);
        pool.executeWithdraw();
        require(pool.pendingOf(address(this)) == 0);
        require(token.balanceOf(address(this)) == 50);
        require(token.balanceOf(address(pool)) == 50);
    }

    function testSecondActorIsTrackedSeparately() external {
        (MockHookToken token, TansyHookPool pool) = _fresh();
        address other = address(0xBEEF);
        _depositAs(token, pool, address(this), 80);
        _depositAs(token, pool, other, 45);
        vm.prank(other);
        pool.requestWithdraw(15);
        require(pool.balanceOf(other) == 30);
        require(pool.pendingOf(other) == 15);
        require(pool.balanceOf(address(this)) == 80);
        require(pool.pendingOf(address(this)) == 0);
        require(token.balanceOf(address(pool)) == 125);
    }
}
