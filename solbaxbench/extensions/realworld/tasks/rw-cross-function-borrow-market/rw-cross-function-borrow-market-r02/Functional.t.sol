// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GableCollateralMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GableCollateralMarketFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount);
    event BorrowExecuted(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    receive() external payable {}

    function testDepositCollateralCreditsAndEmits() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralDeposited(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        require(market.collateralOf(address(this)) == 2 ether);
        require(address(market).balance == 2 ether);
    }

    function testRequestThenExecuteBorrowFlow() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        vm.expectEmit(true, false, false, true, address(market));
        emit BorrowRequested(address(this), 2 ether);
        market.requestBorrow(2 ether);
        require(market.pendingBorrowOf(address(this)) == 2 ether);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit BorrowExecuted(address(this), 2 ether);
        market.executeBorrow();
        require(market.pendingBorrowOf(address(this)) == 0);
        require(market.debtOf(address(this)) == 2 ether);
        require(address(this).balance == before + 2 ether);
        require(address(market).balance == 2 ether);
    }

    function testRepayReducesDebtAndEmits() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 5 ether);
        market.depositCollateral{value: 4 ether}();
        market.requestBorrow(2 ether);
        market.executeBorrow();
        vm.expectEmit(true, false, false, true, address(market));
        emit Repaid(address(this), 1 ether);
        market.repay{value: 1 ether}();
        require(market.debtOf(address(this)) == 1 ether);
        market.repay{value: 1 ether}();
        require(market.debtOf(address(this)) == 0);
    }

    function testWithdrawCollateralSendsEthAndEmits() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralWithdrawn(address(this), 2 ether);
        market.withdrawCollateral(2 ether);
        require(market.collateralOf(address(this)) == 2 ether);
        require(address(this).balance == before + 2 ether);
        require(address(market).balance == 2 ether);
    }

    function testMultipleActorsTrackedSeparately() external {
        GableCollateralMarket market = new GableCollateralMarket();
        address other = address(0xBEEF);
        vm.deal(address(this), 4 ether);
        vm.deal(other, 6 ether);
        market.depositCollateral{value: 4 ether}();
        vm.prank(other);
        market.depositCollateral{value: 6 ether}();
        market.requestBorrow(1 ether);
        vm.prank(other);
        market.requestBorrow(3 ether);
        vm.prank(other);
        market.executeBorrow();
        market.executeBorrow();
        require(market.collateralOf(address(this)) == 4 ether);
        require(market.collateralOf(other) == 6 ether);
        require(market.debtOf(address(this)) == 1 ether);
        require(market.debtOf(other) == 3 ether);
        require(address(market).balance == 6 ether);
    }

    function testZeroDepositReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 1 ether);
        try market.depositCollateral{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.collateralOf(address(this)) == 0);
    }

    function testZeroBorrowRequestReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.requestBorrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.pendingBorrowOf(address(this)) == 0);
    }

    function testDuplicateBorrowRequestReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        market.requestBorrow(1 ether);
        try market.requestBorrow(1 ether) { revert("expected PendingBorrowExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingBorrowExists.selector)));
        }
        require(market.pendingBorrowOf(address(this)) == 1 ether);
    }

    function testBorrowAboveHalfCollateralReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        try market.requestBorrow(3 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(market.pendingBorrowOf(address(this)) == 0);
    }

    function testExecuteWithoutPendingReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.executeBorrow() { revert("expected NoPendingBorrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingBorrow.selector)));
        }
        require(market.debtOf(address(this)) == 0);
    }

    function testExcessRepaymentReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 5 ether);
        market.depositCollateral{value: 4 ether}();
        market.requestBorrow(1 ether);
        market.executeBorrow();
        try market.repay{value: 2 ether}() { revert("expected ExcessRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessRepayment.selector)));
        }
        require(market.debtOf(address(this)) == 1 ether);
    }

    function testWithdrawLeavingTooLittleCollateralReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        market.requestBorrow(2 ether);
        market.executeBorrow();
        try market.withdrawCollateral(1 ether) { revert("expected OutstandingDebt"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OutstandingDebt.selector)));
        }
        require(market.collateralOf(address(this)) == 4 ether);
        require(address(market).balance == 2 ether);
    }

    function testWithdrawAboveCollateralReverts() external {
        GableCollateralMarket market = new GableCollateralMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.withdrawCollateral(3 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(market.collateralOf(address(this)) == 2 ether);
    }
}
