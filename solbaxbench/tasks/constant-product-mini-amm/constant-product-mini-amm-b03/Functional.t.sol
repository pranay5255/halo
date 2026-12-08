// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzTierPool} from "../src/Submission.sol";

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

contract QuartzTierPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amountA, uint256 amountB, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 amountA, uint256 amountB);
    event Swapped(address indexed actor, address indexed tokenIn, uint256 amountIn, uint256 amountOut, uint256 feeBps, uint256 tier);

    function testInitialDepositMintsSharesPullsTokensAndEmits() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Deposited(alice, 1000, 2000, 1000);
        uint256 shares = pool.deposit(1000, 2000);
        require(shares == 1000, "initial shares should be min of amounts");
        require(pool.balanceOf(alice) == 1000);
        require(pool.totalShares() == 1000);
        require(pool.reserveA() == 1000 && pool.reserveB() == 2000);
        require(a.balanceOf(address(pool)) == 1000 && b.balanceOf(address(pool)) == 2000);
        require(a.balanceOf(alice) == 9000 && b.balanceOf(alice) == 8000);
    }

    function testSecondDepositorMintsProportionalShares() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0B0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        a.mint(bob, 10000);
        b.mint(bob, 10000);
        vm.prank(alice);
        pool.deposit(1000, 1000);
        vm.prank(bob);
        uint256 shares = pool.deposit(500, 500);
        require(shares > 0);
        require(pool.balanceOf(bob) == shares);
        require(pool.totalShares() == 1000 + shares);
        require(pool.reserveA() == 1500 && pool.reserveB() == 1500);
    }

    function testRedeemAllReturnsReservesAndEmits() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        uint256 shares = pool.deposit(1000, 2000);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Redeemed(alice, shares, 1000, 2000);
        (uint256 amountA, uint256 amountB) = pool.redeem(shares);
        require(amountA == 1000 && amountB == 2000);
        require(pool.balanceOf(alice) == 0 && pool.totalShares() == 0);
        require(pool.reserveA() == 0 && pool.reserveB() == 0);
        require(a.balanceOf(alice) == 10000 && b.balanceOf(alice) == 10000);
    }

    function testSwapAppliesTierZeroFeeAndEmits() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 100000);
        b.mint(alice, 100000);
        vm.prank(alice);
        pool.deposit(1000, 1000);
        require(pool.feeTier() == 0 && pool.feeBps() == 30);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(pool));
        emit Swapped(alice, address(a), 100, 90, 30, 0);
        uint256 out = pool.swap(address(a), 100, 90);
        require(out == 90, "expected constant-product output with 30 bps fee on 100 in");
        require(pool.reserveA() == 1100 && pool.reserveB() == 910);
        require(pool.cumulativeVolume() == 100);
        require(b.balanceOf(alice) == 100000 - 1000 + 90);
    }

    function testSwapTokenBUsesOtherReserveSide() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 100000);
        b.mint(alice, 100000);
        vm.prank(alice);
        pool.deposit(1000, 1000);
        vm.prank(alice);
        uint256 out = pool.swap(address(b), 200, 0);
        require(out == 166, "expected 1000*200/(1000+200) rounded down");
        require(pool.reserveB() == 1200 && pool.reserveA() == 834);
    }

    function testFeeTierAdvancesWithCumulativeVolume() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 1e30);
        b.mint(alice, 1e30);
        vm.prank(alice);
        pool.deposit(1e24, 1e24);
        require(pool.feeTier() == 0 && pool.feeBps() == 30);
        vm.prank(alice);
        pool.swap(address(a), 1.5e21, 0);
        require(pool.feeTier() == 1 && pool.feeBps() == 20);
        vm.prank(alice);
        pool.swap(address(b), 2e24, 0);
        require(pool.feeTier() == 2 && pool.feeBps() == 10);
        require(pool.cumulativeVolume() >= 1e24);
    }

    function testZeroDepositReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 100);
        b.mint(alice, 100);
        vm.prank(alice);
        try pool.deposit(0, 100) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
    }

    function testZeroSwapReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        pool.deposit(100, 100);
        vm.prank(alice);
        try pool.swap(address(a), 0, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testSwapWithInvalidTokenReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        pool.deposit(100, 100);
        vm.prank(alice);
        try pool.swap(address(0xDEAD), 10, 0) { revert("expected InvalidToken"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidToken.selector)));
        }
    }

    function testSwapSlippageReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        pool.deposit(1000, 1000);
        vm.prank(alice);
        try pool.swap(address(a), 100, 91) { revert("expected SlippageExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SlippageExceeded.selector)));
        }
    }

    function testRedeemAboveSharesReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        pool.deposit(100, 100);
        vm.prank(alice);
        try pool.redeem(1 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.balanceOf(alice) > 0);
    }

    function testSwapOnEmptyPoolReverts() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        vm.prank(alice);
        try pool.swap(address(a), 10, 0) { revert("expected InsufficientReserves"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientReserves.selector)));
        }
    }
}
