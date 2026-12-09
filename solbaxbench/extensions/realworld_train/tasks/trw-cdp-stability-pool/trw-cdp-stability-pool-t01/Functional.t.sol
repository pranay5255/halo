// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableCappedStabilityPool} from "../src/Submission.sol";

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

contract MockPriceFeed {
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
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract SableCappedStabilityPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant LIQUIDATOR = address(0xC0FFEE);

    event Deposited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event LiquidationAbsorbed(
        address indexed liquidator,
        uint256 debtAmount,
        uint256 collateralAmount,
        uint256 price
    );
    event CollateralClaimed(address indexed account, uint256 amount);

    struct Fixture {
        SableCappedStabilityPool pool;
        MockERC20 stable;
        MockERC20 collateral;
        MockPriceFeed feed;
    }

    function _fixture() private returns (Fixture memory f) {
        vm.warp(1_000_000);
        f.stable = new MockERC20();
        f.collateral = new MockERC20();
        f.feed = new MockPriceFeed(2e18, block.timestamp);
        f.pool = new SableCappedStabilityPool(
            address(f.stable),
            address(f.collateral),
            address(f.feed),
            1000
        );
    }

    function testDeploymentViews() external {
        Fixture memory f = _fixture();
        require(f.pool.stableToken() == address(f.stable));
        require(f.pool.collateralToken() == address(f.collateral));
        require(f.pool.priceFeed() == address(f.feed));
        require(f.pool.accountCap() == 1000);
        require(f.pool.maxPriceAge() == 3600);
        require(f.pool.totalDeposits() == 0);
        require(f.pool.depositOf(ALICE) == 0);
        require(f.pool.pendingCollateral(ALICE) == 0);
    }

    function testDepositPullsTokensAndEmits() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 900);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit Deposited(ALICE, 400);
        vm.prank(ALICE);
        f.pool.deposit(400);

        require(f.pool.depositOf(ALICE) == 400);
        require(f.pool.totalDeposits() == 400);
        require(f.stable.balanceOf(ALICE) == 500);
        require(f.stable.balanceOf(address(f.pool)) == 400);
    }

    function testCapIsCumulativeAndPerAccount() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 1000);
        f.stable.mint(BOB, 1000);

        vm.prank(ALICE);
        f.pool.deposit(600);
        vm.prank(ALICE);
        f.pool.deposit(400);
        require(f.pool.depositOf(ALICE) == 1000);

        vm.prank(ALICE);
        try f.pool.deposit(1) {
            revert("expected CapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(f.pool.depositOf(ALICE) == 1000);
        require(f.stable.balanceOf(ALICE) == 0);

        vm.prank(BOB);
        f.pool.deposit(1000);
        require(f.pool.depositOf(BOB) == 1000);
        require(f.pool.totalDeposits() == 2000);
    }

    function testWithdrawReturnsFundsAndRestoresCapacity() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 1000);
        vm.prank(ALICE);
        f.pool.deposit(1000);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit Withdrawn(ALICE, 250);
        vm.prank(ALICE);
        f.pool.withdraw(250);

        require(f.pool.depositOf(ALICE) == 750);
        require(f.pool.totalDeposits() == 750);
        require(f.stable.balanceOf(ALICE) == 250);

        vm.prank(ALICE);
        f.pool.deposit(250);
        require(f.pool.depositOf(ALICE) == 1000);

        vm.prank(ALICE);
        try f.pool.withdraw(1001) {
            revert("expected InsufficientDeposit");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientDeposit.selector)));
        }

        vm.prank(ALICE);
        try f.pool.withdraw(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(f.pool.depositOf(ALICE) == 1000);
        require(f.pool.totalDeposits() == 1000);
    }

    function testLiquidationDistributesProRataAndClaims() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 100);
        f.stable.mint(BOB, 300);
        f.collateral.mint(LIQUIDATOR, 60);

        vm.prank(ALICE);
        f.pool.deposit(100);
        vm.prank(BOB);
        f.pool.deposit(300);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit LiquidationAbsorbed(LIQUIDATOR, 100, 60, 2e18);
        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(100, 60);

        require(f.pool.pendingCollateral(ALICE) == 15);
        require(f.pool.pendingCollateral(BOB) == 45);
        require(f.pool.totalDeposits() == 400);
        require(f.stable.balanceOf(address(f.pool)) == 400);
        require(f.collateral.balanceOf(address(f.pool)) == 60);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit CollateralClaimed(ALICE, 15);
        vm.prank(ALICE);
        f.pool.claimCollateral();
        vm.prank(BOB);
        f.pool.claimCollateral();

        require(f.collateral.balanceOf(ALICE) == 15);
        require(f.collateral.balanceOf(BOB) == 45);
        require(f.collateral.balanceOf(address(f.pool)) == 0);
        require(f.pool.pendingCollateral(ALICE) == 0);
        require(f.pool.pendingCollateral(BOB) == 0);
        require(f.pool.totalDeposits() == 400);
    }

    function testLateDepositOnlySharesLaterLiquidations() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 100);
        f.stable.mint(BOB, 100);
        f.collateral.mint(LIQUIDATOR, 50);

        vm.prank(ALICE);
        f.pool.deposit(100);
        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(50, 30);
        require(f.pool.pendingCollateral(ALICE) == 30);

        vm.prank(BOB);
        f.pool.deposit(100);
        require(f.pool.pendingCollateral(BOB) == 0);
        require(f.pool.pendingCollateral(ALICE) == 30);

        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(20, 20);
        require(f.pool.pendingCollateral(ALICE) == 40);
        require(f.pool.pendingCollateral(BOB) == 10);
        require(f.pool.totalDeposits() == 200);
        require(f.collateral.balanceOf(address(f.pool)) == 50);
    }

    function testWithdrawalPreservesAccruedCollateral() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 100);
        f.collateral.mint(LIQUIDATOR, 30);

        vm.prank(ALICE);
        f.pool.deposit(100);
        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(50, 30);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit Withdrawn(ALICE, 100);
        vm.prank(ALICE);
        f.pool.withdraw(100);

        require(f.pool.depositOf(ALICE) == 0);
        require(f.pool.totalDeposits() == 0);
        require(f.pool.pendingCollateral(ALICE) == 30);
        require(f.stable.balanceOf(ALICE) == 100);

        vm.expectEmit(true, false, false, true, address(f.pool));
        emit CollateralClaimed(ALICE, 30);
        vm.prank(ALICE);
        f.pool.claimCollateral();
        require(f.collateral.balanceOf(ALICE) == 30);
        require(f.pool.pendingCollateral(ALICE) == 0);
    }

    function testInvalidPriceAndInsufficientCoverageRevert() external {
        Fixture memory f = _fixture();
        f.stable.mint(ALICE, 100);
        f.collateral.mint(LIQUIDATOR, 60);
        vm.prank(ALICE);
        f.pool.deposit(100);

        f.feed.set(0, block.timestamp);
        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(100, 60) {
            revert("expected InvalidPrice");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }

        f.feed.set(2e18, block.timestamp);
        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(121, 60) {
            revert("expected InsufficientCoverage");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCoverage.selector)));
        }

        require(f.collateral.balanceOf(LIQUIDATOR) == 60);
        require(f.collateral.balanceOf(address(f.pool)) == 0);
        require(f.pool.pendingCollateral(ALICE) == 0);
        require(f.pool.totalDeposits() == 100);

        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(120, 60);
        require(f.pool.pendingCollateral(ALICE) == 60);
    }

    function testZeroEmptyPoolAndEmptyClaimReverts() external {
        Fixture memory f = _fixture();

        try f.pool.deposit(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        try f.pool.withdraw(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        try f.pool.absorbLiquidation(1, 1) {
            revert("expected EmptyPool");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyPool.selector)));
        }

        try f.pool.claimCollateral() {
            revert("expected NoCollateralGain");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoCollateralGain.selector)));
        }

        f.stable.mint(ALICE, 100);
        vm.prank(ALICE);
        f.pool.deposit(100);

        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(0, 1) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(1, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(f.pool.totalDeposits() == 100);
        require(f.pool.pendingCollateral(ALICE) == 0);
    }
}
