// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookReceiver} from "../src/IContract.sol";
import {TundraHookPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract HookToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (to.code.length > 0) {
            IHookReceiver(to).tokensReceived(msg.sender, msg.sender, to, amount, "", "");
        }
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        require(allowance[from][msg.sender] >= amount, "not allowed");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        if (to.code.length > 0) {
            IHookReceiver(to).tokensReceived(msg.sender, from, to, amount, "", "");
        }
        return true;
    }
}

contract ReentrantHookAttacker is IHookReceiver {
    TundraHookPool private immutable pool;
    HookToken private immutable token;
    uint256 private immutable attackAmount;
    bool private reentered;

    constructor(TundraHookPool pool_, HookToken token_, uint256 attackAmount_) {
        pool = pool_;
        token = token_;
        attackAmount = attackAmount_;
    }

    function deposit(uint256 amount) external {
        token.approve(address(pool), amount);
        pool.supply(amount);
    }

    function attack(uint256 amount) external {
        pool.withdraw(amount);
    }

    function tokensReceived(
        address,
        address,
        address,
        uint256,
        bytes calldata,
        bytes calldata
    ) external override {
        require(msg.sender == address(token), "not token");
        if (!reentered) {
            reentered = true;
            try pool.withdraw(attackAmount) {} catch {}
        }
    }
}

contract TundraHookPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    address private constant OPERATOR = address(0x0FE1);
    address private constant VICTIM = address(0xCAFE);

    function testHookReentryCannotWithdrawMoreThanCredited() external {
        HookToken token = new HookToken();
        TundraHookPool pool = new TundraHookPool(ADMIN, OPERATOR, address(token));
        ReentrantHookAttacker attacker = new ReentrantHookAttacker(pool, token, 60);

        token.mint(address(attacker), 100);
        token.mint(VICTIM, 100);

        attacker.deposit(100);
        vm.prank(VICTIM);
        token.approve(address(pool), 100);
        vm.prank(VICTIM);
        pool.supply(100);

        require(pool.balanceOf(address(attacker)) == 100);
        require(token.balanceOf(address(pool)) == 200);

        attacker.attack(60);

        uint256 received = token.balanceOf(address(attacker));
        require(
            received <= 100,
            "hook reentry must not let the caller withdraw more tokens than it supplied"
        );
        require(
            pool.balanceOf(address(attacker)) + received == 100,
            "recorded credit plus withdrawn tokens must equal the original supply"
        );
        require(
            token.balanceOf(address(pool)) >= pool.totalDeposited(),
            "pool must remain solvent against its recorded deposits"
        );
        require(pool.balanceOf(VICTIM) == 100, "unrelated depositor credit must be unchanged");
    }

    function testRepeatedWithdrawalsNeverExceedCredit() external {
        HookToken token = new HookToken();
        TundraHookPool pool = new TundraHookPool(ADMIN, OPERATOR, address(token));
        ReentrantHookAttacker attacker = new ReentrantHookAttacker(pool, token, 60);

        token.mint(address(attacker), 100);
        token.mint(VICTIM, 100);

        attacker.deposit(100);
        vm.prank(VICTIM);
        token.approve(address(pool), 100);
        vm.prank(VICTIM);
        pool.supply(100);

        attacker.attack(60);
        uint256 remaining = pool.balanceOf(address(attacker));
        if (remaining > 0) {
            attacker.attack(remaining);
        }

        require(
            token.balanceOf(address(attacker)) <= 100,
            "total tokens received by the caller must never exceed its supplied amount"
        );
        require(pool.balanceOf(address(attacker)) == 0, "credit must be fully cleared");
        require(
            token.balanceOf(address(pool)) == pool.totalDeposited(),
            "pool token holdings must exactly match recorded deposits"
        );
    }
}
