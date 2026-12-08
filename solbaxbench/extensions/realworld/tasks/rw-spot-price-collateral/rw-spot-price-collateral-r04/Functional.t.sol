// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FathomCollateralDesk} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract FathomCollateralDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount, uint256 price);
    event BorrowCancelled(address indexed account);
    event BorrowExecuted(address indexed account, uint256 amount, uint256 price);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function _desk() internal returns (FathomCollateralDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool, MockPriceFeed feed) {
        collateral = new MockERC20();
        loan = new MockERC20();
        pool = new MockPool(1000, 1000);
        feed = new MockPriceFeed(1e18, block.timestamp);
        desk = new FathomCollateralDesk(address(collateral), address(loan), address(pool), address(feed));
        collateral.mint(address(this), 1000);
        loan.mint(address(desk), 1000);
    }

    function testConstantsAndAddresses() external {
        (FathomCollateralDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool, MockPriceFeed feed) = _desk();
        require(desk.collateralToken() == address(collateral));
        require(desk.loanToken() == address(loan));
        require(desk.pool() == address(pool));
        require(desk.priceFeed() == address(feed));
        require(desk.timelockDelay() == 30 minutes);
        require(desk.maxPriceAge() == 1 hours);
        require(desk.ltvBps() == 8000);
        require(desk.maxPriceDeviationBps() == 500);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (FathomCollateralDesk desk, MockERC20 collateral, , , ) = _desk();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(address(this), 100);
        desk.deposit(100);
        require(desk.collateralOf(address(this)) == 100);
        require(collateral.balanceOf(address(desk)) == 100);
        require(collateral.balanceOf(address(this)) == 900);
    }

    function testRequestBorrowRecordsPendingAndEmits() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit BorrowRequested(address(this), 50, 1e18);
        desk.requestBorrow(50);
        (uint256 amount, uint256 requestedAt, uint256 requestedPrice, bool active) = desk.pendingBorrow(address(this));
        require(amount == 50);
        require(requestedAt == block.timestamp);
        require(requestedPrice == 1e18);
        require(active);
    }

    function testExecuteBorrowAfterDelayLendsAndClearsRequest() external {
        (FathomCollateralDesk desk, , MockERC20 loan, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.warp(block.timestamp + 31 minutes);
        vm.expectEmit(true, false, false, true, address(desk));
        emit BorrowExecuted(address(this), 50, 1e18);
        desk.executeBorrow();
        require(desk.debtOf(address(this)) == 50);
        require(loan.balanceOf(address(this)) == 50);
        (, , , bool active) = desk.pendingBorrow(address(this));
        require(!active);
    }

    function testExecuteBorrowBeforeDelayReverts() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.warp(block.timestamp + 29 minutes);
        try desk.executeBorrow() { revert("expected RequestNotReady"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotReady.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
    }

    function testCancelBorrowClearsRequest() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.expectEmit(true, false, false, false, address(desk));
        emit BorrowCancelled(address(this));
        desk.cancelBorrow();
        (, , , bool active) = desk.pendingBorrow(address(this));
        require(!active);
        try desk.cancelBorrow() { revert("expected NoPendingBorrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingBorrow.selector)));
        }
    }

    function testExecuteWithoutRequestReverts() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        try desk.executeBorrow() { revert("expected NoPendingBorrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingBorrow.selector)));
        }
    }

    function testDuplicateRequestReverts() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        try desk.requestBorrow(10) { revert("expected RequestAlreadyPending"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyPending.selector)));
        }
    }

    function testRepayReducesDebt() external {
        (FathomCollateralDesk desk, , MockERC20 loan, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.warp(block.timestamp + 31 minutes);
        desk.executeBorrow();
        loan.mint(address(this), 50);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(address(this), 20);
        desk.repay(20);
        require(desk.debtOf(address(this)) == 30);
        require(loan.balanceOf(address(desk)) == 970);
    }

    function testRepayAboveDebtReverts() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.warp(block.timestamp + 31 minutes);
        desk.executeBorrow();
        try desk.repay(51) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(desk.debtOf(address(this)) == 50);
    }

    function testWithdrawCollateralReturnsTokens() external {
        (FathomCollateralDesk desk, MockERC20 collateral, , , ) = _desk();
        desk.deposit(100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralWithdrawn(address(this), 40);
        desk.withdrawCollateral(40);
        require(desk.collateralOf(address(this)) == 60);
        require(collateral.balanceOf(address(this)) == 940);
        require(collateral.balanceOf(address(desk)) == 60);
    }

    function testWithdrawCollateralBlockedByDebt() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(80);
        vm.warp(block.timestamp + 31 minutes);
        desk.executeBorrow();
        try desk.withdrawCollateral(1) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.collateralOf(address(this)) == 100);
    }

    function testWithdrawAboveCollateralReverts() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        desk.deposit(100);
        try desk.withdrawCollateral(101) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
    }

    function testZeroAmountsRevert() external {
        (FathomCollateralDesk desk, , , , ) = _desk();
        bytes4 zero = IContract.ZeroAmount.selector;
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) { require(keccak256(reason) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.requestBorrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) { require(keccak256(reason) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.repay(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) { require(keccak256(reason) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.withdrawCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) { require(keccak256(reason) == keccak256(abi.encodeWithSelector(zero))); }
    }

    function testMultipleActorsAreIndependent() external {
        (FathomCollateralDesk desk, MockERC20 collateral, , , ) = _desk();
        collateral.mint(address(0xBEEF), 500);
        desk.deposit(100);
        vm.prank(address(0xBEEF));
        desk.deposit(200);
        require(desk.collateralOf(address(this)) == 100);
        require(desk.collateralOf(address(0xBEEF)) == 200);
        desk.requestBorrow(50);
        (, , , bool active) = desk.pendingBorrow(address(this));
        require(active);
        (, , , bool otherActive) = desk.pendingBorrow(address(0xBEEF));
        require(!otherActive);
    }
}
