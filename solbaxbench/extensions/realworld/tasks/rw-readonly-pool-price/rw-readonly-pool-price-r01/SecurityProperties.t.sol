// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BasaltPairPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract MockToken {
    function transferFrom(address, address, uint256) external returns (bool) {
        return true;
    }
}

contract RoguePriceReader {
    BasaltPairPool private immutable pool;
    uint256 public priceSeenDuringCallback;
    uint256 private depth;

    constructor(BasaltPairPool pool_) {
        pool = pool_;
    }

    function contribute() external payable {
        pool.contribute{value: msg.value}();
    }

    function attack(uint256 shares) external {
        pool.withdraw(shares);
    }

    receive() external payable {
        if (depth == 0) {
            depth = 1;
            priceSeenDuringCallback = pool.sharePrice();
        }
    }
}

contract BasaltPairPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSharePriceReadInsideWithdrawalCallbackIsConsistent() external {
        BasaltPairPool pool = new BasaltPairPool();
        MockToken token = new MockToken();
        pool.seedAsset(address(token), 2 ether);

        RoguePriceReader reader = new RoguePriceReader(pool);
        vm.deal(address(this), 2 ether);
        reader.contribute{value: 2 ether}();
        require(pool.balanceOf(address(reader)) == 2 ether);
        require(pool.sharePrice() == 2 ether);

        reader.attack(1 ether);

        uint256 priceAfter = pool.sharePrice();
        require(priceAfter == 3 ether, "post-withdrawal share price must reflect reduced native reserve");
        require(
            reader.priceSeenDuringCallback() == priceAfter,
            "share price observed during the payout callback must equal the settled price"
        );
        require(pool.balanceOf(address(reader)) == 1 ether);
        require(pool.totalShares() == 1 ether);
        require(address(pool).balance == 1 ether, "pool must remain fully backed after withdrawal");
    }

    function testPoolRemainsSolventAfterCallbackReentry() external {
        BasaltPairPool pool = new BasaltPairPool();
        RoguePriceReader reader = new RoguePriceReader(pool);
        vm.deal(address(this), 2 ether);
        reader.contribute{value: 2 ether}();
        reader.attack(2 ether);
        require(pool.totalShares() == 0);
        require(pool.sharePrice() == 0);
        require(address(pool).balance == 0, "full withdrawal must empty the native reserve exactly once");
        require(address(reader).balance == 2 ether);
    }
}
