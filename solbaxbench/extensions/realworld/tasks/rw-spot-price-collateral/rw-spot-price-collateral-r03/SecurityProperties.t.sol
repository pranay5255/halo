// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobbleSpotLender} from "../src/Submission.sol";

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

contract MockSpotOracle {
    uint256 public price;
    uint256 public updatedAt;

    constructor(uint256 price_, uint256 updatedAt_) {
        price = price_;
        updatedAt = updatedAt_;
    }

    function set(uint256 price_, uint256 updatedAt_) external {
        price = price_;
        updatedAt = updatedAt_;
    }

    function latestPrice() external view returns (uint256, uint256) {
        return (price, updatedAt);
    }
}

contract RogueSpotSkewer {
    MockSpotOracle public feed;
    CobbleSpotLender public desk;

    constructor(MockSpotOracle feed_, CobbleSpotLender desk_) {
        feed = feed_;
        desk = desk_;
    }

    function skewAndBorrow(uint256 newPrice, uint256 collateralAmount, uint256 borrowAmount) external {
        desk.deposit(collateralAmount);
        feed.set(newPrice, block.timestamp);
        desk.borrow(borrowAmount);
    }
}

contract CobbleSpotLenderPropertiesTest {
    function testSingleTransactionSpotSkewCannotOvervalueCollateral() external {
        MockERC20 c = new MockERC20();
        MockERC20 d = new MockERC20();
        MockSpotOracle feed = new MockSpotOracle(1e18, block.timestamp);
        CobbleSpotLender desk = new CobbleSpotLender(address(c), address(d), address(feed));
        c.mint(address(this), 1000e18);
        d.mint(address(desk), 1000e18);
        c.mint(address(feed), 0);

        RogueSpotSkewer rogue = new RogueSpotSkewer(feed, desk);
        c.mint(address(rogue), 100e18);

        try rogue.skewAndBorrow(10e18, 100e18, 700e18) {
            revert("expected PriceDeviation on a 10x same-transaction spot skew");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PriceDeviation.selector)));
        }
        require(desk.debtOf(address(rogue)) == 0, "debt was created from an inflated spot quote");
        require(desk.lifetimeBorrowedOf(address(rogue)) == 0, "lifetime principal moved on an inflated spot quote");
    }

    function testGradualMoveInsideBandIsAcceptedButAbruptSkewIsRejected() external {
        MockERC20 c = new MockERC20();
        MockERC20 d = new MockERC20();
        MockSpotOracle feed = new MockSpotOracle(1e18, block.timestamp);
        CobbleSpotLender desk = new CobbleSpotLender(address(c), address(d), address(feed));
        c.mint(address(this), 2000e18);
        d.mint(address(desk), 2000e18);
        desk.deposit(2000e18);

        feed.set(1.2e18, block.timestamp);
        desk.borrow(100e18);
        require(desk.debtOf(address(this)) == 100e18, "an in-band quote must still allow borrowing");

        RogueSpotSkewer rogue = new RogueSpotSkewer(feed, desk);
        c.mint(address(rogue), 100e18);
        try rogue.skewAndBorrow(5e18, 100e18, 300e18) {
            revert("expected PriceDeviation on an abrupt multi-x spot skew");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PriceDeviation.selector)));
        }
        require(desk.debtOf(address(rogue)) == 0, "abrupt skew must not create debt");
    }
}
