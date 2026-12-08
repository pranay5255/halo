// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookERC20, IHookReceiver} from "../src/IContract.sol";
import {TansyHookTierPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract TansyHookTierPoolFunctionalTest is IHookReceiver {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Supplied(address indexed account, uint256 gross, uint256 fee, uint256 net);
    event Withdrawn(address indexed account, uint256 gross, uint256 fee, uint256 net);
    event TierChanged(address indexed account, uint8 newTier);

    function onTokenTransfer(address, address, uint256) external override {}

    function _deploy() internal returns (HookToken token, TansyHookTierPool pool) {
        token = new HookToken();
        pool = new TansyHookTierPool(IHookERC20(address(token)));
    }

    function testSupplyCreditsNetAndEmits() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        token.mint(address(this), 100e18);
        token.approve(address(pool), 100e18);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Supplied(address(this), 100e18, 0.3e18, 99.7e18);
        pool.supply(100e18);
        require(pool.balanceOf(address(this)) == 99.7e18);
        require(pool.totalSupplied() == 99.7e18);
        require(pool.feesAccrued() == 0.3e18);
        require(pool.lifetimeVolume(address(this)) == 100e18);
        require(pool.tierOf(address(this)) == 0);
        require(pool.feeBpsFor(address(this)) == 30);
        require(token.balanceOf(address(pool)) == 100e18);
        require(address(pool.token()) == address(token));
    }

    function testTierScheduleChangesWithVolume() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        token.mint(address(this), 100000e18);
        token.approve(address(pool), 100000e18);
        vm.expectEmit(true, false, false, true, address(pool));
        emit TierChanged(address(this), 1);
        pool.supply(1000e18);
        require(pool.tierOf(address(this)) == 1);
        require(pool.feeBpsFor(address(this)) == 20);
        pool.supply(9000e18);
        require(pool.tierOf(address(this)) == 2);
        require(pool.feeBpsFor(address(this)) == 10);
        pool.supply(90000e18);
        require(pool.tierOf(address(this)) == 3);
        require(pool.feeBpsFor(address(this)) == 5);
        require(pool.lifetimeVolume(address(this)) == 100000e18);
    }

    function testWithdrawSendsNetAndEmits() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        token.mint(address(this), 100e18);
        token.approve(address(pool), 100e18);
        pool.supply(100e18);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 99.7e18, 0.2991e18, 99.4009e18);
        pool.withdraw(99.7e18);
        require(pool.balanceOf(address(this)) == 0);
        require(pool.totalSupplied() == 0);
        require(pool.feesAccrued() == 0.5991e18);
        require(pool.lifetimeVolume(address(this)) == 199.7e18);
        require(token.balanceOf(address(this)) == 99.4009e18);
        require(token.balanceOf(address(pool)) == 0.5991e18);
    }

    function testMultipleActorsAreTrackedSeparately() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        address other = address(0xBEEF);
        token.mint(address(this), 100e18);
        token.mint(other, 200e18);
        token.approve(address(pool), 100e18);
        vm.prank(other);
        token.approve(address(pool), 200e18);
        pool.supply(100e18);
        vm.prank(other);
        pool.supply(200e18);
        require(pool.balanceOf(address(this)) == 99.7e18);
        require(pool.balanceOf(other) == 199.4e18);
        require(pool.lifetimeVolume(other) == 200e18);
        require(pool.totalSupplied() == 299.1e18);
        require(pool.feesAccrued() == 0.9e18);
    }

    function testZeroSupplyReverts() external {
        (, TansyHookTierPool pool) = _deploy();
        try pool.supply(0) { require(false); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalSupplied() == 0);
    }

    function testZeroWithdrawReverts() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        token.mint(address(this), 10e18);
        token.approve(address(pool), 10e18);
        pool.supply(10e18);
        try pool.withdraw(0) { require(false); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.balanceOf(address(this)) == 9.97e18);
    }

    function testWithdrawAboveBalanceReverts() external {
        (HookToken token, TansyHookTierPool pool) = _deploy();
        token.mint(address(this), 10e18);
        token.approve(address(pool), 10e18);
        pool.supply(10e18);
        try pool.withdraw(11e18) { require(false); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(pool.balanceOf(address(this)) == 9.97e18);
    }

    function testCallbackFromNonTokenReverts() external {
        (, TansyHookTierPool pool) = _deploy();
        try pool.onTokenTransfer(address(this), address(this), 1) { require(false); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotToken.selector)));
        }
    }
}
