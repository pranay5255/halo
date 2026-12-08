// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken, IHookReceiver} from "../src/IContract.sol";
import {TansyHookPool} from "../src/Submission.sol";

contract MockHookToken is IHookToken {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowance;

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

contract RogueHookHolder is IHookReceiver {
    TansyHookPool private immutable pool;
    bool private armed;
    uint256 public reentries;

    constructor(TansyHookPool pool_, MockHookToken token_) {
        pool = pool_;
        token_.approve(address(pool_), type(uint256).max);
    }

    function deposit(uint256 amount) external {
        pool.deposit(amount);
    }

    function request(uint256 amount) external {
        pool.requestWithdraw(amount);
    }

    function execute() external {
        armed = true;
        pool.executeWithdraw();
        armed = false;
    }

    function onTokensReceived(address, address, address, uint256, bytes calldata) external override {
        if (armed && reentries == 0) {
            reentries = 1;
            try pool.executeWithdraw() {} catch {}
        }
    }
}

contract TansyHookPoolPropertiesTest {
    function _setup() internal returns (MockHookToken token, TansyHookPool pool, RogueHookHolder rogue, uint256 amount) {
        token = new MockHookToken();
        pool = new TansyHookPool(token);
        rogue = new RogueHookHolder(pool, token);
        amount = 1000;
        token.mint(address(rogue), 2 * amount);
        rogue.deposit(2 * amount);
        rogue.request(amount);
    }

    function testExecuteWithdrawPaysPendingExactlyOnce() external {
        (MockHookToken token, TansyHookPool pool, RogueHookHolder rogue, uint256 amount) = _setup();
        require(pool.pendingOf(address(rogue)) == amount);
        rogue.execute();
        require(rogue.reentries() == 1, "token callback must have fired during payout");
        require(token.balanceOf(address(rogue)) == amount, "pending amount must be paid out exactly once");
        require(pool.pendingOf(address(rogue)) == 0, "pending amount must be cleared");
        require(pool.balanceOf(address(rogue)) == amount, "recorded deposited balance must remain intact");
    }

    function testPoolTokenHoldingsCoverRecordedAmountsAfterCallback() external {
        (MockHookToken token, TansyHookPool pool, RogueHookHolder rogue, uint256 amount) = _setup();
        rogue.execute();
        uint256 recorded = pool.balanceOf(address(rogue)) + pool.pendingOf(address(rogue));
        require(token.balanceOf(address(pool)) == recorded, "pool token holdings must equal recorded deposited plus pending amounts");
        require(token.balanceOf(address(pool)) == amount);
    }
}
