// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MapleBatchPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name;
    string public symbol;
    uint8 public decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory name_, string memory symbol_) {
        name = name_;
        symbol = symbol_;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MapleBatchPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LiquidityAdded(address indexed provider, uint256 amount0, uint256 amount1, uint256 sharesMinted);
    event LiquidityRemoved(address indexed provider, uint256 sharesBurned, uint256 amount0, uint256 amount1);

    function _deploy() private returns (MapleBatchPool pool, MockToken token0, MockToken token1) {
        token0 = new MockToken("Token0", "TK0");
        token1 = new MockToken("Token1", "TK1");
        pool = new MapleBatchPool(address(token0), address(token1));
    }

    function _seedLiquidity(MapleBatchPool pool, MockToken token0, MockToken token1, address provider, uint256 amount0, uint256 amount1) private {
        token0.mint(provider, amount0);
        token1.mint(provider, amount1);
        vm.startPrank(provider);
        token0.approve(address(pool), type(uint256).max);
        token1.approve(address(pool), type(uint256).max);
        pool.addLiquidity(amount0, amount1, 1);
        vm.stopPrank();
    }

    function testInitialAddLiquidityMintsSharesAndEmits() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        token0.mint(address(this), 100);
        token1.mint(address(this), 400);
        token0.approve(address(pool), type(uint256).max);
        token1.approve(address(pool), type(uint256).max);

        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityAdded(address(this), 100, 400, 200);
        (uint256 used0, uint256 used1, uint256 sharesOut) = pool.addLiquidity(100, 400, 200);

        require(used0 == 100);
        require(used1 == 400);
        require(sharesOut == 200);
        require(pool.totalShares() == 200);
        require(pool.shareBalanceOf(address(this)) == 200);
        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        require(reserve0 == 100 && reserve1 == 400);
        require(token0.balanceOf(address(pool)) == 100);
        require(token1.balanceOf(address(pool)) == 400);
    }

    function testSecondProviderGetsProportionalShares() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        _seedLiquidity(pool, token0, token1, alice, 100, 400);
        _seedLiquidity(pool, token0, token1, bob, 50, 200);

        require(pool.shareBalanceOf(alice) == 200);
        require(pool.shareBalanceOf(bob) == 100);
        require(pool.totalShares() == 300);
        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        require(reserve0 == 150 && reserve1 == 600);
    }

    function testRemoveLiquidityReturnsProportionalAssetsAndEmits() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        token0.mint(address(this), 100);
        token1.mint(address(this), 400);
        token0.approve(address(pool), type(uint256).max);
        token1.approve(address(pool), type(uint256).max);
        pool.addLiquidity(100, 400, 1);

        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityRemoved(address(this), 50, 25, 100);
        (uint256 out0, uint256 out1) = pool.removeLiquidity(50, 25, 100);

        require(out0 == 25 && out1 == 100);
        require(pool.shareBalanceOf(address(this)) == 150);
        require(pool.totalShares() == 150);
        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        require(reserve0 == 75 && reserve1 == 300);
        require(token0.balanceOf(address(this)) == 25);
        require(token1.balanceOf(address(this)) == 100);
    }

    function testBatchSwapToken0ForToken1ProcessesSeveralRecipients() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        address provider = address(0x1111);
        address trader = address(0x2222);
        address r1 = address(0x3333);
        address r2 = address(0x4444);

        _seedLiquidity(pool, token0, token1, provider, 100, 100);
        token0.mint(trader, 50);
        vm.startPrank(trader);
        token0.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 25;
        amounts[1] = 25;
        address[] memory recipients = new address[](2);
        recipients[0] = r1;
        recipients[1] = r2;

        uint256 totalOut = pool.batchSwapToken0ForToken1(amounts, recipients, 1);
        vm.stopPrank();

        require(totalOut > 0);
        require(token1.balanceOf(r1) > 0);
        require(token1.balanceOf(r2) > 0);
        require(token1.balanceOf(r1) + token1.balanceOf(r2) == totalOut);
        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        require(reserve0 == 150);
        require(reserve1 + totalOut == 100);
    }

    function testBatchSwapToken1ForToken0ProcessesSeveralRecipients() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        address provider = address(0x5555);
        address trader = address(0x6666);
        address r1 = address(0x7777);
        address r2 = address(0x8888);

        _seedLiquidity(pool, token0, token1, provider, 100, 100);
        token1.mint(trader, 50);
        vm.startPrank(trader);
        token1.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 25;
        amounts[1] = 25;
        address[] memory recipients = new address[](2);
        recipients[0] = r1;
        recipients[1] = r2;

        uint256 totalOut = pool.batchSwapToken1ForToken0(amounts, recipients, 1);
        vm.stopPrank();

        require(totalOut > 0);
        require(token0.balanceOf(r1) > 0);
        require(token0.balanceOf(r2) > 0);
        require(token0.balanceOf(r1) + token0.balanceOf(r2) == totalOut);
        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        require(reserve1 == 150);
        require(reserve0 + totalOut == 100);
    }

    function testBatchSwapLengthMismatchReverts() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        _seedLiquidity(pool, token0, token1, address(this), 100, 100);
        token0.mint(address(this), 10);
        token0.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 4;
        amounts[1] = 6;
        address[] memory recipients = new address[](1);
        recipients[0] = address(0x1234);

        try pool.batchSwapToken0ForToken1(amounts, recipients, 1) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)));
        }
    }

    function testBatchSwapZeroRecipientReverts() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        _seedLiquidity(pool, token0, token1, address(this), 100, 100);
        token0.mint(address(this), 10);
        token0.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10;
        address[] memory recipients = new address[](1);
        recipients[0] = address(0);

        try pool.batchSwapToken0ForToken1(amounts, recipients, 1) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testRemoveLiquidityAboveBalanceReverts() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        _seedLiquidity(pool, token0, token1, address(this), 100, 100);

        try pool.removeLiquidity(101, 0, 0) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
    }

    function testAddLiquidityBelowMinimumSharesReverts() external {
        (MapleBatchPool pool, MockToken token0, MockToken token1) = _deploy();
        token0.mint(address(this), 100);
        token1.mint(address(this), 400);
        token0.approve(address(pool), type(uint256).max);
        token1.approve(address(pool), type(uint256).max);

        try pool.addLiquidity(100, 400, 201) {
            revert("expected SharesTooLow");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SharesTooLow.selector)));
        }
    }
}
