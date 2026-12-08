// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrTimelockPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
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

contract ZephyrTimelockPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 shares, uint256 amountA, uint256 amountB);
    event SwapRequested(uint256 indexed requestId, address indexed trader, bool aToB, uint256 amountIn, uint256 readyAt);
    event SwapExecuted(uint256 indexed requestId, address indexed trader, bool aToB, uint256 amountIn, uint256 amountOut);

    function _deploy() private returns (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) {
        a = new MockERC20();
        b = new MockERC20();
        pool = new ZephyrTimelockPool(address(a), address(b), 100);
    }

    function testAddLiquidityMintsSharesAndTracksReserves() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityAdded(alice, 1000, 2000, 3000);
        uint256 minted = pool.addLiquidity(1000, 2000);
        require(minted == 3000);
        require(pool.balanceOf(alice) == 3000);
        require(pool.totalShares() == 3000);
        require(pool.reserveA() == 1000 && pool.reserveB() == 2000);
        require(a.balanceOf(address(pool)) == 1000 && b.balanceOf(address(pool)) == 2000);
    }

    function testSecondProviderGetsProportionalShares() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        a.mint(bob, 10000);
        b.mint(bob, 10000);
        vm.prank(alice);
        pool.addLiquidity(1000, 1000);
        vm.prank(bob);
        uint256 minted = pool.addLiquidity(500, 500);
        require(minted == 1000);
        require(pool.balanceOf(alice) == 2000 && pool.balanceOf(bob) == 1000);
        require(pool.totalShares() == 3000);
        require(pool.reserveA() == 1500 && pool.reserveB() == 1500);
    }

    function testRemoveLiquidityBurnsAndPaysOut() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        pool.addLiquidity(1000, 2000);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityRemoved(alice, 1500, 500, 1000);
        pool.removeLiquidity(1500);
        require(pool.balanceOf(alice) == 1500);
        require(pool.totalShares() == 1500);
        require(a.balanceOf(alice) == 9500 && b.balanceOf(alice) == 9000);
        require(pool.reserveA() == 500 && pool.reserveB() == 1000);
    }

    function testRequestSwapRecordsPendingAndEmits() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 10000);
        b.mint(alice, 10000);
        vm.prank(alice);
        pool.addLiquidity(5000, 5000);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(pool));
        emit SwapRequested(0, alice, true, 100, block.timestamp + 100);
        uint256 id = pool.requestSwap(true, 100, 1);
        require(id == 0);
        (address trader, bool aToB, uint256 amountIn, uint256 minOut, uint256 readyAt) = pool.pendingSwap(id);
        require(trader == alice && aToB && amountIn == 100 && minOut == 1);
        require(readyAt == block.timestamp + 100);
    }

    function testExecuteSwapAfterDelayHappyPath() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 20000);
        b.mint(alice, 10000);
        vm.prank(alice);
        pool.addLiquidity(10000, 10000);
        vm.prank(alice);
        uint256 id = pool.requestSwap(true, 1000, 900);
        vm.warp(block.timestamp + 100);
        uint256 bBefore = b.balanceOf(alice);
        vm.expectEmit(true, true, false, true, address(pool));
        emit SwapExecuted(id, alice, true, 1000, 906);
        pool.executeSwap(id);
        require(b.balanceOf(alice) - bBefore == 906);
        require(pool.reserveA() == 11000);
        require(pool.reserveB() == 10000 - 906);
        (address trader, , , , ) = pool.pendingSwap(id);
        require(trader == address(0));
    }

    function testExecuteSwapBeforeReadyReverts() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 20000);
        b.mint(alice, 10000);
        vm.prank(alice);
        pool.addLiquidity(10000, 10000);
        vm.prank(alice);
        uint256 id = pool.requestSwap(true, 100, 1);
        try pool.executeSwap(id) { revert("expected NotReady"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotReady.selector)));
        }
    }

    function testExecuteUnknownRequestReverts() external {
        (, , ZephyrTimelockPool pool) = _deploy();
        try pool.executeSwap(42) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
    }

    function testZeroRequestSwapReverts() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        pool.addLiquidity(500, 500);
        vm.prank(alice);
        try pool.requestSwap(true, 0, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroAddLiquidityReverts() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        try pool.addLiquidity(0, 10) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
    }

    function testRemoveTooManySharesReverts() external {
        (MockERC20 a, MockERC20 b, ZephyrTimelockPool pool) = _deploy();
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);
        b.mint(alice, 1000);
        vm.prank(alice);
        pool.addLiquidity(100, 100);
        vm.prank(alice);
        try pool.removeLiquidity(201) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.balanceOf(alice) == 200);
    }
}
