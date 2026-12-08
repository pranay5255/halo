// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken, IHookRecipient} from "../src/IContract.sol";
import {QuillstoneHookPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract HookToken is IHookToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function _notify(address from, address to, uint256 amount) internal {
        if (to.code.length > 0) {
            try IHookRecipient(to).onTokenTransfer(from, to, amount) {} catch {}
        }
        if (from.code.length > 0) {
            try IHookRecipient(from).onTokenTransfer(from, to, amount) {} catch {}
        }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        _notify(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        require(allowance[from][msg.sender] >= amount, "not allowed");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        _notify(from, to, amount);
        return true;
    }
}

contract RogueHookHolder is IHookRecipient {
    QuillstoneHookPool private immutable pool;
    uint256 private depth;
    uint256 private reentryAmount;

    constructor(QuillstoneHookPool pool_, uint256 reentryAmount_) {
        pool = pool_;
        reentryAmount = reentryAmount_;
    }

    function attack(uint256 amount) external {
        pool.supply(amount);
    }

    function onTokenTransfer(address, address, uint256) external override {
        if (depth == 0) {
            depth = 1;
            try pool.supply(reentryAmount) {} catch {}
        }
    }
}

contract QuillstoneHookPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testHookReentryCannotInflateAccountingBeyondCap() external {
        HookToken token = new HookToken();
        uint256 cap = 100;
        QuillstoneHookPool pool = new QuillstoneHookPool(IHookToken(address(token)), cap);

        RogueHookHolder rogue = new RogueHookHolder(pool, 100);
        token.mint(address(rogue), 200);
        vm.prank(address(rogue));
        token.approve(address(pool), 200);

        try rogue.attack(100) {} catch {}

        require(
            pool.totalSupplied() == pool.balanceOf(address(rogue)),
            "total credited must equal the rogue account's credited balance"
        );
        require(
            pool.balanceOf(address(rogue)) <= cap,
            "per-account cap must hold even under transfer-hook reentry"
        );
        require(
            pool.totalSupplied() == token.balanceOf(address(pool)),
            "pool accounting must match tokens actually held"
        );
    }

    function testHookReentryCannotDoubleCountSupply() external {
        HookToken token = new HookToken();
        QuillstoneHookPool pool = new QuillstoneHookPool(IHookToken(address(token)), 1000);

        RogueHookHolder rogue = new RogueHookHolder(pool, 50);
        token.mint(address(rogue), 100);
        vm.prank(address(rogue));
        token.approve(address(pool), 100);

        try rogue.attack(50) {} catch {}

        uint256 credited = pool.balanceOf(address(rogue));
        require(
            pool.totalSupplied() == credited,
            "a reentrant supply must not count twice in the total"
        );
        require(
            token.balanceOf(address(pool)) == credited,
            "tokens held must equal the single credited amount"
        );
    }
}
