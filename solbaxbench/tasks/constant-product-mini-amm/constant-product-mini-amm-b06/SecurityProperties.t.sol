// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MapleBatchPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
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

contract MapleBatchPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setupPool() private returns (MapleBatchPool pool, MockToken token0, MockToken token1, address trader) {
        token0 = new MockToken("Token0", "TK0");
        token1 = new MockToken("Token1", "TK1");
        pool = new MapleBatchPool(address(token0), address(token1));

        address provider = address(0xAAA1);
        trader = address(0xBBB2);

        token0.mint(provider, 100);
        token1.mint(provider, 100);
        vm.startPrank(provider);
        token0.approve(address(pool), type(uint256).max);
        token1.approve(address(pool), type(uint256).max);
        pool.addLiquidity(100, 100, 1);
        vm.stopPrank();

        token0.mint(trader, 50);
        vm.startPrank(trader);
        token0.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    function testBatchSwapUsesFloorPerEntryForToken0ToToken1() external {
        (MapleBatchPool pool, , MockToken token1, address trader) = _setupPool();

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 25;
        amounts[1] = 25;
        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1111);
        recipients[1] = address(0x2222);

        (uint256 reserve0, uint256 reserve1) = pool.getReserves();
        uint256 expected0 = reserve1 * amounts[0] / (reserve0 + amounts[0]);
        reserve0 += amounts[0];
        reserve1 -= expected0;
        uint256 expected1 = reserve1 * amounts[1] / (reserve0 + amounts[1]);
        uint256 expectedTotal = expected0 + expected1;

        vm.prank(trader);
        uint256 totalOut = pool.batchSwapToken0ForToken1(amounts, recipients, expectedTotal);

        require(totalOut == expectedTotal, "batch total should match floor simulation");
        require(token1.balanceOf(recipients[0]) == expected0, "first recipient mismatch");
        require(token1.balanceOf(recipients[1]) == expected1, "second recipient mismatch");
    }

    function testConstantProductDoesNotDecreaseAfterBatchSwap() external {
        (MapleBatchPool pool, , , address trader) = _setupPool();

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 25;
        amounts[1] = 25;
        address[] memory recipients = new address[](2);
        recipients[0] = address(0xABCD);
        recipients[1] = address(0xBCDE);

        (uint256 before0, uint256 before1) = pool.getReserves();
        uint256 beforeK = before0 * before1;

        vm.prank(trader);
        pool.batchSwapToken0ForToken1(amounts, recipients, 1);

        (uint256 after0, uint256 after1) = pool.getReserves();
        uint256 afterK = after0 * after1;
        require(afterK >= beforeK, "constant product decreased");
    }
}
