// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FathomCollateralDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address who) external;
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

contract MockPool {
    uint256 public reserveCollateral;
    uint256 public reserveLoan;

    constructor(uint256 c, uint256 l) {
        reserveCollateral = c;
        reserveLoan = l;
    }

    function setReserves(uint256 c, uint256 l) external {
        reserveCollateral = c;
        reserveLoan = l;
    }

    function getReserves() external view returns (uint256, uint256) {
        return (reserveCollateral, reserveLoan);
    }
}

contract MockPriceFeed {
    uint80 public roundId;
    int256 public answer;
    uint256 public updatedAt;
    uint80 public answeredInRound;

    constructor(int256 answer_, uint256 updatedAt_) {
        roundId = 1;
        answer = answer_;
        updatedAt = updatedAt_;
        answeredInRound = 1;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function setRound(uint80 roundId_, uint80 answeredInRound_) external {
        roundId = roundId_;
        answeredInRound = answeredInRound_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (roundId, answer, updatedAt, updatedAt, answeredInRound);
    }
}

contract RoguePoolSkewer {
    MockPool public pool;
    FathomCollateralDesk public desk;

    constructor(MockPool pool_, FathomCollateralDesk desk_) {
        pool = pool_;
        desk = desk_;
    }

    function skewAndExecute() external {
        pool.setReserves(10, 1000);
        desk.executeBorrow();
    }
}

contract FathomCollateralDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setup() internal returns (FathomCollateralDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool, MockPriceFeed feed) {
        collateral = new MockERC20();
        loan = new MockERC20();
        pool = new MockPool(1000, 1000);
        feed = new MockPriceFeed(1e18, block.timestamp);
        desk = new FathomCollateralDesk(address(collateral), address(loan), address(pool), address(feed));
        collateral.mint(address(this), 1000);
        loan.mint(address(desk), 100000);
    }

    function testStaleFeedQuoteBlocksBorrowRequest() external {
        (FathomCollateralDesk desk, , , , MockPriceFeed feed) = _setup();
        desk.deposit(100);
        vm.warp(block.timestamp + 2 hours);
        feed.set(1e18, block.timestamp - 2 hours);
        try desk.requestBorrow(50) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        (, , , bool active) = desk.pendingBorrow(address(this));
        require(!active, "a stale quote must not create a pending request");
    }

    function testIncompleteFeedRoundIsRejected() external {
        (FathomCollateralDesk desk, , , , MockPriceFeed feed) = _setup();
        desk.deposit(100);
        feed.setRound(5, 4);
        try desk.requestBorrow(50) { revert("expected StalePrice for an unanswered round"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        feed.set(1e18, block.timestamp + 1 hours);
        try desk.requestBorrow(50) { revert("expected StalePrice for a future timestamp"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        feed.set(-1, block.timestamp);
        try desk.requestBorrow(50) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
    }

    function testSkewedPoolReservesCannotOvervalueCollateralAtExecution() external {
        (FathomCollateralDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool, MockPriceFeed feed) = _setup();
        RoguePoolSkewer skewer = new RoguePoolSkewer(pool, desk);
        collateral.mint(address(skewer), 1000);
        vm.prank(address(skewer));
        desk.deposit(100);
        vm.prank(address(skewer));
        desk.requestBorrow(500);
        vm.warp(block.timestamp + 31 minutes);
        feed.set(1e18, block.timestamp);
        try skewer.skewAndExecute() { revert("expected InsufficientCollateral under the true feed price"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.debtOf(address(skewer)) == 0, "debt was created against an inflated pool spot price");
        require(loan.balanceOf(address(skewer)) == 0, "loan tokens left the desk on a manipulated quote");
    }
}
