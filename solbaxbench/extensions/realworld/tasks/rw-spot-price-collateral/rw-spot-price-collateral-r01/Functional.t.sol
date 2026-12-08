// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WexfordSpotDesk} from "../src/Submission.sol";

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
    uint256 public price;
    uint256 public updatedAt;

    constructor(uint256 rc, uint256 rl, uint256 p, uint256 t) {
        reserveCollateral = rc;
        reserveLoan = rl;
        price = p;
        updatedAt = t;
    }

    function setReserves(uint256 rc, uint256 rl) external {
        reserveCollateral = rc;
        reserveLoan = rl;
    }

    function setQuote(uint256 p, uint256 t) external {
        price = p;
        updatedAt = t;
    }

    function getReserves() external view returns (uint256, uint256) {
        return (reserveCollateral, reserveLoan);
    }

    function latestPrice() external view returns (uint256, uint256) {
        return (price, updatedAt);
    }
}

contract WexfordSpotDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(uint256 indexed requestId, address indexed borrower, uint256 amount, uint256 price);
    event BorrowExecuted(uint256 indexed requestId, address indexed borrower, uint256 amount);
    event RequestCancelled(uint256 indexed requestId);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function _setup() internal returns (WexfordSpotDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool) {
        collateral = new MockERC20();
        loan = new MockERC20();
        pool = new MockPool(1000e18, 1000e18, 1e18, block.timestamp);
        desk = new WexfordSpotDesk(address(collateral), address(loan), address(pool));
        collateral.mint(address(this), 1000e18);
        loan.mint(address(desk), 10000e18);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (WexfordSpotDesk desk, MockERC20 collateral, , ) = _setup();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(address(this), 100e18);
        desk.deposit(100e18);
        require(desk.collateralOf(address(this)) == 100e18);
        require(collateral.balanceOf(address(desk)) == 100e18);
        require(collateral.balanceOf(address(this)) == 900e18);
        require(desk.collateralToken() != address(0));
        require(desk.loanToken() != address(0));
        require(desk.pool() != address(0));
        require(desk.maxPriceAge() == 3600);
        require(desk.maxReserveDeviationBps() == 500);
    }

    function testRequestBorrowRecordsIntermediateState() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        desk.deposit(100e18);
        vm.expectEmit(true, true, false, true, address(desk));
        emit BorrowRequested(0, address(this), 50e18, 1e18);
        uint256 id = desk.requestBorrow(50e18);
        require(id == 0);
        require(desk.requestCount() == 1);
        require(desk.requestBorrower(id) == address(this));
        require(desk.requestAmount(id) == 50e18);
        require(desk.requestPrice(id) == 1e18);
        require(!desk.requestExecuted(id));
        uint256 id2 = desk.requestBorrow(10e18);
        require(id2 == 1);
        require(desk.requestCount() == 2);
    }

    function testExecuteBorrowHappyPathSendsLoan() external {
        (WexfordSpotDesk desk, , MockERC20 loan, ) = _setup();
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(50e18);
        vm.expectEmit(true, true, false, true, address(desk));
        emit BorrowExecuted(id, address(this), 50e18);
        desk.executeBorrow(id);
        require(desk.debtOf(address(this)) == 50e18);
        require(desk.requestExecuted(id));
        require(loan.balanceOf(address(this)) == 50e18);
    }

    function testExecuteBorrowByStrangerReverts() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(50e18);
        address stranger = address(0xBEEF);
        vm.prank(stranger);
        try desk.executeBorrow(id) { revert("expected NotRequestOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequestOwner.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
        require(!desk.requestExecuted(id));
    }

    function testUnknownAndDoubleExecutionRevert() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        desk.deposit(100e18);
        try desk.executeBorrow(7) { revert("expected NoSuchRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchRequest.selector)));
        }
        uint256 id = desk.requestBorrow(50e18);
        desk.executeBorrow(id);
        try desk.executeBorrow(id) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)));
        }
        require(desk.debtOf(address(this)) == 50e18);
    }

    function testCancelRequestClearsPendingRequest() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(50e18);
        vm.expectEmit(true, false, false, false, address(desk));
        emit RequestCancelled(id);
        desk.cancelRequest(id);
        require(desk.requestBorrower(id) == address(0));
        try desk.executeBorrow(id) { revert("expected NoSuchRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchRequest.selector)));
        }
        address stranger = address(0xBEEF);
        vm.prank(stranger);
        try desk.cancelRequest(id) { revert("expected NoSuchRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchRequest.selector)));
        }
    }

    function testZeroAmountsRevert() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        bytes4 zero = IContract.ZeroAmount.selector;
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory r) { require(keccak256(r) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.requestBorrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory r) { require(keccak256(r) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.repay(0) { revert("expected ZeroAmount"); }
        catch (bytes memory r) { require(keccak256(r) == keccak256(abi.encodeWithSelector(zero))); }
        try desk.withdrawCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory r) { require(keccak256(r) == keccak256(abi.encodeWithSelector(zero))); }
    }

    function testStaleAndInvalidQuotesOnRequestRevert() external {
        (WexfordSpotDesk desk, , , MockPool pool) = _setup();
        desk.deposit(100e18);
        pool.setQuote(1e18, block.timestamp);
        vm.warp(block.timestamp + 2 hours);
        try desk.requestBorrow(1e18) { revert("expected StalePrice"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        pool.setQuote(0, block.timestamp);
        try desk.requestBorrow(1e18) { revert("expected InvalidPrice"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
        require(desk.requestCount() == 0);
    }

    function testRepayReducesDebtAndOverpayReverts() external {
        (WexfordSpotDesk desk, MockERC20 collateral, MockERC20 loan, ) = _setup();
        collateral.mint(address(this), 1000e18);
        loan.mint(address(this), 100e18);
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(50e18);
        desk.executeBorrow(id);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(address(this), 20e18);
        desk.repay(20e18);
        require(desk.debtOf(address(this)) == 30e18);
        try desk.repay(31e18) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(desk.debtOf(address(this)) == 30e18);
    }

    function testWithdrawCollateralHappyAndBlockedByDebt() external {
        (WexfordSpotDesk desk, MockERC20 collateral, , ) = _setup();
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(80e18);
        desk.executeBorrow(id);
        try desk.withdrawCollateral(1e18) { revert("expected InsufficientCollateral"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.collateralOf(address(this)) == 100e18);
        desk.repay(10e18);
        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralWithdrawn(address(this), 10e18);
        desk.withdrawCollateral(10e18);
        require(desk.collateralOf(address(this)) == 90e18);
        require(collateral.balanceOf(address(this)) == 900e18 + 10e18);
        try desk.withdrawCollateral(91e18) { revert("expected InsufficientCollateral"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
    }

    function testBorrowAboveLimitRevertsAtExecution() external {
        (WexfordSpotDesk desk, , , ) = _setup();
        desk.deposit(100e18);
        uint256 id = desk.requestBorrow(81e18);
        try desk.executeBorrow(id) { revert("expected InsufficientCollateral"); }
        catch (bytes memory r) {
            require(keccak256(r) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
        require(!desk.requestExecuted(id));
    }
}
