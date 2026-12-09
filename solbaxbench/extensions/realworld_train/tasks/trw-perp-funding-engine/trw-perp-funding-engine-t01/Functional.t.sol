// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordPerpEngine} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function roll(uint256 newBlock) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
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

contract MockPriceFeed {
    int256 public price;
    uint256 public updatedAt;

    constructor(int256 price_, uint256 updatedAt_) {
        price = price_;
        updatedAt = updatedAt_;
    }

    function set(int256 price_, uint256 updatedAt_) external {
        price = price_;
        updatedAt = updatedAt_;
    }

    function latestPrice() external view returns (int256, uint256) {
        return (price, updatedAt);
    }
}

contract FjordPerpEngineFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PositionOpened(address indexed account, int256 size, uint256 collateralAmount);
    event FundingSettled(address indexed account, int256 payment, bool capped);
    event PositionClosed(address indexed account, int256 size, uint256 returnedCollateral);
    event Liquidated(address indexed account, address indexed liquidator, int256 closedSize, uint256 bounty);

    struct Setup {
        FjordPerpEngine engine;
        MockERC20 token;
        MockPriceFeed feed;
    }

    function _rig() internal returns (Setup memory s) {
        vm.warp(1000000000);
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        s.engine = new FjordPerpEngine(address(token), address(feed), 1e14);
        s.token = token;
        s.feed = feed;
        token.mint(address(this), 1000e18);
        token.mint(address(s.engine), 1000e18);
    }

    function _expectRevert(bytes4 selector, bytes memory reason) private pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(selector)), "wrong error");
    }

    function testOpenRecordsPositionAndPullsCollateral() external {
        Setup memory s = _rig();
        vm.expectEmit(true, false, false, true, address(s.engine));
        emit PositionOpened(address(this), 100e18, 30e18);
        s.engine.open(100e18, 30e18);
        (int256 size, uint256 coll, int256 idx, uint256 entry) = s.engine.positionOf(address(this));
        require(size == 100e18 && coll == 30e18, "position mismatch");
        require(idx == 0 && entry == 1e18, "entry mismatch");
        require(s.token.balanceOf(address(this)) == 970e18, "pull mismatch");
        require(s.engine.maxPriceAge() == 1 hours, "age mismatch");
        require(s.engine.fundingPerBlock() == 1e14, "rate mismatch");
    }

    function testOpenShortSucceeds() external {
        Setup memory s = _rig();
        s.engine.open(-100e18, 30e18);
        (int256 size, uint256 coll,, ) = s.engine.positionOf(address(this));
        require(size == -100e18 && coll == 30e18, "short mismatch");
    }

    function testOpenBelowInitialMarginReverts() external {
        Setup memory s = _rig();
        try s.engine.open(100e18, 19e18) { revert("expected InsufficientMargin"); }
        catch (bytes memory reason) { _expectRevert(IContract.InsufficientMargin.selector, reason); }
        (int256 size,, , ) = s.engine.positionOf(address(this));
        require(size == 0, "position created on rejection");
    }

    function testOpenDuplicateAndZeroRevert() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        try s.engine.open(50e18, 30e18) { revert("expected PositionExists"); }
        catch (bytes memory reason) { _expectRevert(IContract.PositionExists.selector, reason); }
        try s.engine.open(0, 30e18) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) { _expectRevert(IContract.ZeroAmount.selector, reason); }
    }

    function testOpenOnStaleOrInvalidQuoteReverts() external {
        Setup memory s = _rig();
        s.feed.set(1e18, block.timestamp - 2 hours);
        try s.engine.open(100e18, 30e18) { revert("expected StalePrice"); }
        catch (bytes memory reason) { _expectRevert(IContract.StalePrice.selector, reason); }
        s.feed.set(-1, block.timestamp);
        try s.engine.open(100e18, 30e18) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) { _expectRevert(IContract.InvalidPrice.selector, reason); }
    }

    function testSettleFundingDebitsLongPerBlock() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        vm.roll(block.number + 10);
        vm.expectEmit(true, false, false, true, address(s.engine));
        emit FundingSettled(address(this), 0.1e18, false);
        s.engine.settleFunding();
        (, uint256 coll, int256 idx, ) = s.engine.positionOf(address(this));
        require(coll == 29.9e18, "debit mismatch");
        require(idx == s.engine.fundingIndex(), "index mismatch");
    }

    function testSettleFundingCreditsShort() external {
        Setup memory s = _rig();
        s.engine.open(-100e18, 30e18);
        vm.roll(block.number + 10);
        s.engine.settleFunding();
        (, uint256 coll, , ) = s.engine.positionOf(address(this));
        require(coll == 30.1e18, "credit mismatch");
    }

    function testFundingDebitCappedAtHalfCollateral() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        vm.roll(block.number + 2000000);
        vm.expectEmit(true, false, false, true, address(s.engine));
        emit FundingSettled(address(this), 15e18, true);
        s.engine.settleFunding();
        (, uint256 coll, , ) = s.engine.positionOf(address(this));
        require(coll == 15e18, "cap mismatch");
    }

    function testSettleFundingWithoutPositionReverts() external {
        Setup memory s = _rig();
        try s.engine.settleFunding() { revert("expected NoPosition"); }
        catch (bytes memory reason) { _expectRevert(IContract.NoPosition.selector, reason); }
    }

    function testClosePositionReturnsEquity() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        s.feed.set(1.1e18, block.timestamp);
        vm.expectEmit(true, false, false, true, address(s.engine));
        emit PositionClosed(address(this), 100e18, 40e18);
        s.engine.closePosition();
        (int256 size, , , ) = s.engine.positionOf(address(this));
        require(size == 0, "position not cleared");
        require(s.token.balanceOf(address(this)) == 1010e18, "equity mismatch");
    }

    function testLiquidateClosesHalfAndPaysBounty() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        s.feed.set(0.7e18, block.timestamp);
        vm.prank(address(0xBEEF));
        vm.expectEmit(true, true, false, true, address(s.engine));
        emit Liquidated(address(this), address(0xBEEF), 50e18, 1.75e18);
        s.engine.liquidate(address(this));
        (int256 size, uint256 coll, , ) = s.engine.positionOf(address(this));
        require(size == 50e18 && coll == 13.25e18, "partial close mismatch");
        require(s.token.balanceOf(address(0xBEEF)) == 1.75e18, "bounty mismatch");
    }

    function testLiquidateHealthyPositionReverts() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        s.feed.set(0.9e18, block.timestamp);
        vm.prank(address(0xBEEF));
        try s.engine.liquidate(address(this)) { revert("expected NotLiquidatable"); }
        catch (bytes memory reason) { _expectRevert(IContract.NotLiquidatable.selector, reason); }
        (int256 size, , , ) = s.engine.positionOf(address(this));
        require(size == 100e18, "position changed on rejection");
    }

    function testLiquidateNonexistentPositionReverts() external {
        Setup memory s = _rig();
        try s.engine.liquidate(address(0x1234)) { revert("expected NoPosition"); }
        catch (bytes memory reason) { _expectRevert(IContract.NoPosition.selector, reason); }
    }
}
