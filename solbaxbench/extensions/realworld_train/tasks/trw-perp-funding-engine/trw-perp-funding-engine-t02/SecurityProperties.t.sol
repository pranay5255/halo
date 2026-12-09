// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableFathomFundingEngine} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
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

contract MockPerpPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (uint80(1), answer, updatedAt, updatedAt, uint80(1));
    }
}

contract SableFathomFundingEnginePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    SableFathomFundingEngine private engine;
    MockERC20 private token;
    MockPerpPriceFeed private feed;

    function _setup() private {
        vm.warp(1_000_000);
        token = new MockERC20();
        feed = new MockPerpPriceFeed(2e18, block.timestamp);
        engine = new SableFathomFundingEngine(address(token), address(feed), 4000);
        token.mint(ALICE, 10000);
        token.mint(BOB, 10000);
        vm.prank(ALICE);
        engine.openPosition(500, 1000);
    }

    function _assertPosition(
        address account,
        uint256 expectedCollateral,
        uint256 expectedSize,
        int256 expectedEntry
    ) private view {
        (uint256 collateral, uint256 size, int256 entry) = engine.positionOf(account);
        require(collateral == expectedCollateral, "collateral changed");
        require(size == expectedSize, "size changed");
        require(entry == expectedEntry, "entry index changed");
    }

    function _requestIsActive(uint256 requestId) private view returns (bool active) {
        (, , , , , , , , active) = engine.liquidationRequest(requestId);
    }

    function _expectError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected revert data"
        );
    }

    function testStaleQuoteBlocksPositionCreationAndWithdrawal() external {
        _setup();
        vm.warp(block.timestamp + engine.maxPriceAge() + 1);

        vm.prank(BOB);
        try engine.openPosition(500, 1000) {
            revert("stale quote opened a position");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.StalePrice.selector);
        }
        _assertPosition(BOB, 0, 0, 0);
        require(engine.openInterest() == 1000, "stale quote changed open interest");

        vm.prank(ALICE);
        try engine.withdrawCollateral(1) {
            revert("stale quote changed collateral");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.StalePrice.selector);
        }
        _assertPosition(ALICE, 500, 1000, 0);
        require(engine.fundingIndex() == 0, "rejected quote advanced funding");
        require(token.balanceOf(ALICE) == 9500, "rejected withdrawal moved tokens");
    }

    function testStaleQuoteBlocksLiquidationRequestAndFundingSettlement() external {
        _setup();
        feed.set(6e18, block.timestamp);
        vm.warp(block.timestamp + engine.maxPriceAge() + 1);

        vm.prank(BOB);
        try engine.requestLiquidation(ALICE, 400) {
            revert("stale quote recorded a liquidation request");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.StalePrice.selector);
        }

        _assertPosition(ALICE, 500, 1000, 0);
        require(!_requestIsActive(1), "stale quote recorded intermediate state");
        require(engine.fundingIndex() == 0, "stale request advanced funding");
        require(engine.openInterest() == 1000, "stale request changed open interest");
    }

    function testFundingAccumulatorRejectsOutOfRangeElapsedTime() external {
        _setup();
        uint256 start = uint256(engine.lastFundingUpdate());
        vm.warp(start + 10_000_000_000);

        try engine.syncFunding() {
            revert("out-of-range funding update was accepted");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.FundingRange.selector);
        }
        require(engine.fundingIndex() == 0, "index changed on rejected update");
        require(engine.lastFundingUpdate() == uint64(start), "timestamp changed on rejected update");

        vm.warp(start + 1000);
        engine.syncFunding();
        require(engine.fundingIndex() == 1e15, "bounded update did not resume correctly");
        require(engine.lastFundingUpdate() == start + 1000, "bounded timestamp mismatch");
    }
}
