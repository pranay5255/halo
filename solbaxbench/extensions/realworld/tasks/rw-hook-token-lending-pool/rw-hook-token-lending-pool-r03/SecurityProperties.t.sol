// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookERC20, IHookReceiver} from "../src/IContract.sol";
import {TansyHookTierPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract HookToken is IHookERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function _notify(address who, address from, address to, uint256 amount) internal {
        if (who.code.length > 0) {
            IHookReceiver(who).onTokenTransfer(from, to, amount);
        }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        _notify(msg.sender, msg.sender, to, amount);
        _notify(to, msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "bal");
        require(allowance[from][msg.sender] >= amount, "allow");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        _notify(from, from, to, amount);
        _notify(to, from, to, amount);
        return true;
    }
}

contract WithdrawHookAttacker is IHookReceiver {
    TansyHookTierPool private immutable pool;
    uint256 private immutable amount;
    bool private armed;
    bool private entered;

    constructor(TansyHookTierPool pool_, uint256 amount_) {
        pool = pool_;
        amount = amount_;
    }

    function arm() external {
        armed = true;
    }

    function attackWithdraw() external {
        pool.withdraw(amount);
    }

    function onTokenTransfer(address, address to, uint256) external override {
        if (armed && !entered && to == address(this)) {
            entered = true;
            try pool.withdraw(amount) {} catch {}
        }
    }
}

contract TansyHookTierPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testHookCallbackCannotDoublePayWithdrawal() external {
        HookToken token = new HookToken();
        TansyHookTierPool pool = new TansyHookTierPool(IHookERC20(address(token)));
        address funder = address(0xF00D);
        token.mint(funder, 1000e18);
        vm.prank(funder);
        token.approve(address(pool), 1000e18);
        vm.prank(funder);
        pool.supply(1000e18);

        WithdrawHookAttacker attacker = new WithdrawHookAttacker(pool, 99.7e18);
        token.mint(address(attacker), 100e18);
        vm.prank(address(attacker));
        token.approve(address(pool), 100e18);
        vm.prank(address(attacker));
        pool.supply(100e18);

        attacker.arm();
        attacker.attackWithdraw();

        require(token.balanceOf(address(attacker)) == 99.4009e18, "attacker must be paid exactly one net amount");
        require(pool.balanceOf(address(attacker)) == 0, "attacker credited balance must be cleared once");
        require(pool.totalSupplied() == 997e18, "total must drop by exactly one gross withdrawal");
        require(pool.feesAccrued() == 3.5991e18, "fees must accrue exactly once per operation");
        require(pool.lifetimeVolume(address(attacker)) == 199.7e18, "volume must count supply plus one withdrawal");
        require(token.balanceOf(address(pool)) == pool.totalSupplied() + pool.feesAccrued(), "pool token balance must back credits and fees");
        require(pool.balanceOf(funder) == 997e18, "unrelated depositor credit must be unchanged");
    }
}
