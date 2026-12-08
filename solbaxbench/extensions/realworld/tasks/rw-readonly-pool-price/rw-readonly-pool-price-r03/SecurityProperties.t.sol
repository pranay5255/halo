// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BasaltSharePool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RoguePriceReader {
    BasaltSharePool private immutable pool;
    uint256 public lastPrice;
    uint256 public lastShares;
    bool private recorded;

    constructor(BasaltSharePool pool_) {
        pool = pool_;
    }

    function deposit(address token, uint256 tokenAmount) external payable {
        MockToken(token).approve(address(pool), tokenAmount);
        pool.deposit{value: msg.value}(tokenAmount);
    }

    function attack(uint256 shares) external {
        pool.withdraw(shares);
    }

    receive() external payable {
        if (!recorded) {
            recorded = true;
            lastPrice = pool.sharePrice();
            lastShares = pool.sharesOf(address(this));
        }
    }
}

contract BasaltSharePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSharePriceReadInsideWithdrawalCallbackIsConsistent() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        RoguePriceReader reader = new RoguePriceReader(pool);
        vm.deal(address(reader), 20 ether);
        token.mint(address(reader), 10e18);
        reader.deposit{value: 10 ether}(address(token), 10e18);
        require(pool.sharesOf(address(reader)) == 20e18);

        reader.attack(20e18);

        require(reader.lastShares() == 0, "share balance observed in callback must already be burned");
        require(reader.lastPrice() == pool.sharePrice(), "price observed in callback must match settled state");
        require(reader.lastPrice() == 0, "empty pool must quote zero inside the callback");
        require(pool.totalShares() == 0);
        require(pool.reserveToken() == 0);
        require(pool.reserveEth() == 0.2 ether);
    }
}
