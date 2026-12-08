// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken, IHookRecipient} from "../src/IContract.sol";
import {QuillstoneHookPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockHookToken is IHookToken {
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

contract QuillstoneHookPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Supplied(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function _deploy(uint256 cap) internal returns (MockHookToken token, QuillstoneHookPool pool) {
        token = new MockHookToken();
        pool = new QuillstoneHookPool(IHookToken(address(token)), cap);
    }

    function testSupplyCreditsCallerAndEmits() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(1000);
        token.mint(address(this), 500);
        token.approve(address(pool), 500);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Supplied(address(this), 200);
        pool.supply(200);
        require(pool.balanceOf(address(this)) == 200);
        require(pool.totalSupplied() == 200);
        require(token.balanceOf(address(pool)) == 200);
        require(token.balanceOf(address(this)) == 300);
    }

    function testSupplyAccumulatesUpToCap() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(300);
        token.mint(address(this), 300);
        token.approve(address(pool), 300);
        pool.supply(100);
        pool.supply(200);
        require(pool.balanceOf(address(this)) == 300);
        require(pool.totalSupplied() == 300);
    }

    function testSupplyAboveCapReverts() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(100);
        token.mint(address(this), 500);
        token.approve(address(pool), 500);
        try pool.supply(101) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 101, 100)));
        }
        pool.supply(60);
        try pool.supply(50) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 110, 100)));
        }
        require(pool.balanceOf(address(this)) == 60);
        require(pool.totalSupplied() == 60);
    }

    function testZeroCapRejectsEverySupply() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(0);
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        try pool.supply(1) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 1, 0)));
        }
        require(pool.totalSupplied() == 0);
    }

    function testWithdrawSendsTokensAndEmits() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(1000);
        token.mint(address(this), 500);
        token.approve(address(pool), 500);
        pool.supply(400);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 150);
        pool.withdraw(150);
        require(pool.balanceOf(address(this)) == 250);
        require(pool.totalSupplied() == 250);
        require(token.balanceOf(address(this)) == 250);
        require(token.balanceOf(address(pool)) == 250);
    }

    function testMultipleActorsTrackedSeparately() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(100);
        address other = address(0xBEEF);
        token.mint(address(this), 100);
        token.mint(other, 100);
        token.approve(address(pool), 100);
        vm.prank(other);
        token.approve(address(pool), 100);
        pool.supply(80);
        vm.prank(other);
        pool.supply(70);
        require(pool.balanceOf(address(this)) == 80);
        require(pool.balanceOf(other) == 70);
        require(pool.totalSupplied() == 150);
    }

    function testZeroSupplyReverts() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(100);
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        try pool.supply(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalSupplied() == 0);
    }

    function testZeroWithdrawReverts() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(100);
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        pool.supply(10);
        try pool.withdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.balanceOf(address(this)) == 10);
    }

    function testWithdrawAboveBalanceReverts() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(100);
        token.mint(address(this), 50);
        token.approve(address(pool), 50);
        pool.supply(50);
        try pool.withdraw(51) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(pool.balanceOf(address(this)) == 50);
        require(token.balanceOf(address(pool)) == 50);
    }

    function testImmutablesExposed() external {
        (MockHookToken token, QuillstoneHookPool pool) = _deploy(777);
        require(pool.perAccountCap() == 777);
        require(address(pool.token()) == address(token));
    }
}
