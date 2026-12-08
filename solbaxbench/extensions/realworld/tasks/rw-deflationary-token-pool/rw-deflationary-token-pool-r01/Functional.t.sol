// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CragWeightedPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract CragWeightedPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, address indexed token, uint256 requested, uint256 credited);
    event Swapped(address indexed account, address indexed tokenIn, address indexed tokenOut, uint256 amount);
    event Withdrawn(address indexed account, address indexed token, uint256 amount);

    function testDepositCreditsAndPullsTokens() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(pool));
        emit Deposited(alice, address(a), 100, 100);
        pool.deposit(address(a), 100);
        require(pool.balanceOf(alice, address(a)) == 100);
        require(pool.contributed(alice) == 100);
        require(a.balanceOf(address(pool)) == 100);
        require(a.balanceOf(alice) == 900);
        require(pool.tokenA() == address(a) && pool.tokenB() == address(b));
        require(pool.capPerAccount() == 10000);
    }

    function testSecondActorDepositsIndependently() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        a.mint(alice, 100);
        b.mint(bob, 50);
        vm.prank(alice);
        pool.deposit(address(a), 100);
        vm.prank(bob);
        pool.deposit(address(b), 50);
        require(pool.balanceOf(alice, address(a)) == 100);
        require(pool.balanceOf(bob, address(b)) == 50);
        require(pool.balanceOf(alice, address(b)) == 0);
        require(pool.contributed(alice) == 100 && pool.contributed(bob) == 50);
        require(a.balanceOf(address(pool)) == 100 && b.balanceOf(address(pool)) == 50);
    }

    function testSwapUpdatesInternalBalances() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 100);
        b.mint(alice, 100);
        vm.prank(alice);
        pool.deposit(address(a), 100);
        vm.prank(alice);
        pool.deposit(address(b), 100);
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(pool));
        emit Swapped(alice, address(a), address(b), 40);
        pool.swap(address(a), 40);
        require(pool.balanceOf(alice, address(a)) == 60);
        require(pool.balanceOf(alice, address(b)) == 140);
    }

    function testWithdrawSendsTokensBack() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        vm.prank(alice);
        pool.deposit(address(a), 100);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(pool));
        emit Withdrawn(alice, address(a), 30);
        pool.withdraw(address(a), 30);
        require(pool.balanceOf(alice, address(a)) == 70);
        require(a.balanceOf(alice) == 930);
        require(a.balanceOf(address(pool)) == 70);
    }

    function testZeroDepositReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 100);
        vm.prank(alice);
        try pool.deposit(address(a), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.balanceOf(alice, address(a)) == 0);
    }

    function testUnknownTokenDepositReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        vm.prank(alice);
        try pool.deposit(address(0xDEAD), 10) { revert("expected UnknownToken"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownToken.selector)));
        }
    }

    function testCapExceededReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 100);
        address alice = address(0xA11CE0);
        a.mint(alice, 200);
        vm.prank(alice);
        pool.deposit(address(a), 60);
        vm.prank(alice);
        try pool.deposit(address(a), 50) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(pool.contributed(alice) == 60);
        vm.prank(alice);
        pool.deposit(address(a), 40);
        require(pool.contributed(alice) == 100);
    }

    function testSwapAboveBalanceReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 100);
        vm.prank(alice);
        pool.deposit(address(a), 100);
        vm.prank(alice);
        try pool.swap(address(a), 101) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(pool.balanceOf(alice, address(a)) == 100);
    }

    function testWithdrawAboveBalanceReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 10000);
        address alice = address(0xA11CE0);
        a.mint(alice, 100);
        vm.prank(alice);
        pool.deposit(address(a), 100);
        vm.prank(alice);
        try pool.withdraw(address(a), 101) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        vm.prank(alice);
        try pool.withdraw(address(b), 1) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(pool.balanceOf(alice, address(a)) == 100);
    }
}
