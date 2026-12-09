// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableFathomFundingEngine} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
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

contract SableFathomFundingEngineFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    SableFathomFundingEngine private engine;
    MockERC20 private token;
    MockPerpPriceFeed private feed;

    event FundingAdvanced(int256 fundingIndex, uint256 elapsed);
    event PositionOpened(address indexed trader, uint256 collateralAmount, uint256 size, int256 entryFundingIndex);
    event CollateralDeposited(address indexed trader, uint256 amount, uint256 collateralAfter);
    event CollateralWithdrawn(address indexed trader, uint256 amount, uint256 collateralAfter);
    event LiquidationRequested(
        uint256 indexed requestId,
        address indexed liquidator,
        address indexed trader,
        uint256 closeSize,
        uint256 quotedPrice,
        uint256 collateralAfterFunding,
        int256 fundingIndex
    );
    event LiquidationExecuted(
        uint256 indexed requestId,
        address indexed liquidator,
        address indexed trader,
        uint256 closeSize,
        uint256 collateralSeized,
        uint256 remainingSize,
        uint256 remainingCollateral
    );

    function _setup() private {
        vm.warp(1_000_000);
        token = new MockERC20();
        feed = new MockPerpPriceFeed(2e18, block.timestamp);
        engine = new SableFathomFundingEngine(address(token), address(feed), 4000);
        token.mint(ALICE, 10000);
        token.mint(BOB, 10000);
    }

    function _openAlice() private {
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
        require(collateral == expectedCollateral, "collateral mismatch");
        require(size == expectedSize, "size mismatch");
        require(entry == expectedEntry, "entry index mismatch");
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

    function testOpenPositionEmitsAndRecordsState() external {
        _setup();
        vm.expectEmit(true, false, false, true, address(engine));
        emit PositionOpened(ALICE, 500, 1000, 0);
        vm.prank(ALICE);
        engine.openPosition(500, 1000);

        _assertPosition(ALICE, 500, 1000, 0);
        require(engine.openInterest() == 1000, "open interest mismatch");
        require(token.balanceOf(ALICE) == 9500, "trader token balance mismatch");
        require(token.balanceOf(address(engine)) == 500, "engine token balance mismatch");
        require(engine.collateralToken() == address(token), "token configuration mismatch");
        require(engine.priceFeed() == address(feed), "feed configuration mismatch");
    }

    function testTwoTradersHaveIndependentPositions() external {
        _setup();
        _openAlice();
        vm.prank(BOB);
        engine.openPosition(600, 1200);

        _assertPosition(ALICE, 500, 1000, 0);
        _assertPosition(BOB, 600, 1200, 0);
        require(engine.openInterest() == 2200, "combined open interest mismatch");
        require(engine.closeFactorBps() == 4000, "close factor mismatch");
        require(engine.maxPriceAge() == 3600, "price age mismatch");
        require(engine.requestLifetime() == 300, "request lifetime mismatch");
        require(engine.initialMarginBps() == 2000, "initial margin mismatch");
        require(engine.maintenanceMarginBps() == 1000, "maintenance margin mismatch");
        require(engine.fundingRatePerSecond() == 1e12, "funding rate mismatch");
    }

    function testDepositCollateralEmitsAndIncreasesBalance() external {
        _setup();
        _openAlice();
        vm.expectEmit(true, false, false, true, address(engine));
        emit CollateralDeposited(ALICE, 100, 600);
        vm.prank(ALICE);
        engine.depositCollateral(100);

        _assertPosition(ALICE, 600, 1000, 0);
        require(token.balanceOf(ALICE) == 9400, "deposit was not pulled");
        require(engine.openInterest() == 1000, "deposit changed open interest");
    }

    function testFundingIsAppliedOncePerPositionUpdate() external {
        _setup();
        _openAlice();
        vm.warp(block.timestamp + 1000);

        vm.expectEmit(false, false, false, true, address(engine));
        emit FundingAdvanced(1e15, 1000);
        engine.syncFunding();
        require(engine.fundingIndex() == 1e15, "funding index mismatch");
        require(engine.lastFundingUpdate() == block.timestamp, "funding timestamp mismatch");

        vm.prank(ALICE);
        engine.depositCollateral(25);
        _assertPosition(ALICE, 524, 1000, 1e15);

        vm.prank(ALICE);
        engine.depositCollateral(5);
        _assertPosition(ALICE, 529, 1000, 1e15);
        require(token.balanceOf(ALICE) == 9470, "funding test token balance mismatch");
        require(engine.fundingIndex() == 1e15, "funding advanced without elapsed time");
    }

    function testWithdrawCollateralAllowsExactInitialMargin() external {
        _setup();
        _openAlice();
        vm.expectEmit(true, false, false, true, address(engine));
        emit CollateralWithdrawn(ALICE, 100, 400);
        vm.prank(ALICE);
        engine.withdrawCollateral(100);

        _assertPosition(ALICE, 400, 1000, 0);
        require(token.balanceOf(ALICE) == 9600, "withdrawal was not sent");

        vm.prank(ALICE);
        try engine.withdrawCollateral(1) {
            revert("expected InsufficientCollateral");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InsufficientCollateral.selector);
        }
        _assertPosition(ALICE, 400, 1000, 0);
    }

    function testOpenValidationAndDuplicatePositionReverts() external {
        _setup();
        vm.prank(ALICE);
        try engine.openPosition(399, 1000) {
            revert("expected InsufficientCollateral");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InsufficientCollateral.selector);
        }

        vm.prank(ALICE);
        try engine.openPosition(0, 1000) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.ZeroAmount.selector);
        }

        _openAlice();
        vm.prank(ALICE);
        try engine.openPosition(500, 1) {
            revert("expected PositionAlreadyOpen");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.PositionAlreadyOpen.selector);
        }
        _assertPosition(ALICE, 500, 1000, 0);
        require(token.balanceOf(ALICE) == 9500, "failed opens moved tokens");
    }

    function testNonPositiveFeedAnswersRejectOpening() external {
        _setup();
        feed.set(0, block.timestamp);
        vm.prank(ALICE);
        try engine.openPosition(500, 1000) {
            revert("expected InvalidPrice for zero");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InvalidPrice.selector);
        }

        feed.set(-1, block.timestamp);
        vm.prank(ALICE);
        try engine.openPosition(500, 1000) {
            revert("expected InvalidPrice for negative answer");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InvalidPrice.selector);
        }
        _assertPosition(ALICE, 0, 0, 0);
        require(token.balanceOf(ALICE) == 10000, "invalid quotes moved tokens");
    }

    function testRequestedPartialLiquidationExecutesAgainstSnapshot() external {
        _setup();
        _openAlice();
        feed.set(6e18, block.timestamp);

        vm.expectEmit(true, true, true, true, address(engine));
        emit LiquidationRequested(1, BOB, ALICE, 400, 6e18, 500, 0);
        vm.prank(BOB);
        engine.requestLiquidation(ALICE, 400);
        require(_requestIsActive(1), "request was not recorded");
        require(engine.openInterest() == 1000, "request changed open interest");

        vm.expectEmit(true, true, true, true, address(engine));
        emit LiquidationExecuted(1, BOB, ALICE, 400, 200, 600, 300);
        vm.prank(BOB);
        engine.executeLiquidation(1);

        _assertPosition(ALICE, 300, 600, 0);
        require(engine.openInterest() == 600, "execution open interest mismatch");
        require(token.balanceOf(BOB) == 10200, "liquidator allotment mismatch");
        require(token.balanceOf(address(engine)) == 300, "remaining engine tokens mismatch");
        require(!_requestIsActive(1), "request remained active");
    }

    function testLiquidationRequestHealthAndBoundsRevert() external {
        _setup();
        _openAlice();
        try engine.requestLiquidation(ALICE, 400) {
            revert("expected PositionHealthy");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.PositionHealthy.selector);
        }

        feed.set(6e18, block.timestamp);
        try engine.requestLiquidation(ALICE, 401) {
            revert("expected CloseFactorExceeded");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.CloseFactorExceeded.selector);
        }

        try engine.requestLiquidation(ALICE, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.ZeroAmount.selector);
        }

        try engine.requestLiquidation(BOB, 1) {
            revert("expected NoPosition");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NoPosition.selector);
        }
        require(!_requestIsActive(1), "failed request was recorded");
        _assertPosition(ALICE, 500, 1000, 0);
    }

    function testRequesterRestrictionAndExpiry() external {
        _setup();
        _openAlice();
        feed.set(6e18, block.timestamp);
        vm.prank(BOB);
        engine.requestLiquidation(ALICE, 400);

        try engine.executeLiquidation(1) {
            revert("expected NotRequester");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NotRequester.selector);
        }

        vm.warp(block.timestamp + 301);
        vm.prank(BOB);
        try engine.executeLiquidation(1) {
            revert("expected RequestExpired");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.RequestExpired.selector);
        }
        require(_requestIsActive(1), "failed executions consumed request");
        _assertPosition(ALICE, 500, 1000, 0);
    }

    function testPositionChangeInvalidatesRecordedRequest() external {
        _setup();
        _openAlice();
        feed.set(6e18, block.timestamp);
        vm.prank(BOB);
        engine.requestLiquidation(ALICE, 400);

        vm.prank(ALICE);
        engine.depositCollateral(10);
        vm.prank(BOB);
        try engine.executeLiquidation(1) {
            revert("expected PositionChanged");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.PositionChanged.selector);
        }

        _assertPosition(ALICE, 510, 1000, 0);
        require(_requestIsActive(1), "changed snapshot consumed request");
        require(token.balanceOf(BOB) == 10000, "failed execution paid liquidator");
    }
}
