// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EmberlineBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes calldata revertData) external;
}

contract EmberlineBorrowMarketFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralPosted(address indexed user, uint256 amount);
    event BorrowRequested(address indexed user, uint256 indexed requestId, uint256 amount, uint256 unlockAt);
    event BorrowExecuted(address indexed user, uint256 indexed requestId, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event CollateralExited(address indexed user, uint256 amount);

    receive() external payable {}

    function testPostCollateralCreditsAndEmits() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralPosted(address(this), 1 ether);
        market.postCollateral{value: 1 ether}();
        require(market.collateralOf(address(this)) == 1 ether);
        require(market.totalCollateral() == 1 ether);
        require(address(market).balance == 1 ether);
    }

    function testZeroCollateralReverts() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        market.postCollateral{value: 0}();
        require(market.totalCollateral() == 0);
    }

    function testRequestBorrowStoresRequestAndEmits() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.postCollateral{value: 2 ether}();
        uint256 unlockAt = block.timestamp + market.BORROW_DELAY();
        vm.expectEmit(true, true, false, true, address(market));
        emit BorrowRequested(address(this), 0, 1 ether, unlockAt);
        uint256 id = market.requestBorrow(1 ether);
        require(id == 0);
        (uint256 amount, uint256 storedUnlock, bool executed) = market.getRequest(id);
        require(amount == 1 ether);
        require(storedUnlock == unlockAt);
        require(!executed);
    }

    function testRequestBorrowRevertsOnBadAmount() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.postCollateral{value: 1 ether}();
        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        market.requestBorrow(0);
        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientCollateral.selector));
        market.requestBorrow(2 ether);
    }

    function testExecuteBorrowRespectsDelayAndRecordsDebt() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 3 ether);
        market.postCollateral{value: 2 ether}();
        uint256 id = market.requestBorrow(1 ether);
        vm.expectRevert(abi.encodeWithSelector(IContract.DelayNotElapsed.selector));
        market.executeBorrow(id);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        uint256 before = address(this).balance;
        vm.expectEmit(true, true, false, true, address(market));
        emit BorrowExecuted(address(this), id, 1 ether);
        market.executeBorrow(id);
        require(market.debtOf(address(this)) == 1 ether);
        require(market.totalDebt() == 1 ether);
        require(address(this).balance == before + 1 ether);
        (, , bool executed) = market.getRequest(id);
        require(executed);
    }

    function testExecuteBorrowRevertsOnUnknownOrRepeatRequest() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 3 ether);
        market.postCollateral{value: 2 ether}();
        uint256 id = market.requestBorrow(1 ether);
        vm.expectRevert(abi.encodeWithSelector(IContract.RequestNotFound.selector));
        market.executeBorrow(99);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        market.executeBorrow(id);
        vm.expectRevert(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector));
        market.executeBorrow(id);
    }

    function testRepayReducesDebtAndEmits() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 4 ether);
        market.postCollateral{value: 2 ether}();
        uint256 id = market.requestBorrow(1 ether);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        market.executeBorrow(id);
        vm.expectRevert(abi.encodeWithSelector(IContract.ExcessRepayment.selector));
        market.repay{value: 2 ether}();
        vm.expectEmit(true, false, false, true, address(market));
        emit Repaid(address(this), 0.5 ether);
        market.repay{value: 0.5 ether}();
        require(market.debtOf(address(this)) == 0.5 ether);
        require(market.totalDebt() == 0.5 ether);
        market.repay{value: 0.5 ether}();
        require(market.debtOf(address(this)) == 0);
        require(market.totalDebt() == 0);
        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        market.repay{value: 0}();
        vm.expectRevert(abi.encodeWithSelector(IContract.NoOutstandingDebt.selector));
        market.repay{value: 1 ether}();
    }

    function testExitCollateralSendsEthAndEmits() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 3 ether);
        market.postCollateral{value: 2 ether}();
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralExited(address(this), 1 ether);
        market.exitCollateral(1 ether);
        require(market.collateralOf(address(this)) == 1 ether);
        require(market.totalCollateral() == 1 ether);
        require(address(this).balance == before + 1 ether);
        require(address(market).balance == 1 ether);
    }

    function testExitCollateralRevertsOnBadAmount() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.postCollateral{value: 1 ether}();
        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        market.exitCollateral(0);
        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientCollateral.selector));
        market.exitCollateral(2 ether);
        require(market.collateralOf(address(this)) == 1 ether);
    }

    function testExitCollateralBlockedByOutstandingDebt() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        vm.deal(address(this), 3 ether);
        market.postCollateral{value: 2 ether}();
        uint256 id = market.requestBorrow(1 ether);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        market.executeBorrow(id);
        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientCollateral.selector));
        market.exitCollateral(2 ether);
        market.exitCollateral(1 ether);
        require(market.collateralOf(address(this)) == 1 ether);
        require(market.debtOf(address(this)) == 1 ether);
    }

    function testMultipleActorsTrackedSeparately() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 3 ether);
        market.postCollateral{value: 2 ether}();
        vm.prank(other);
        market.postCollateral{value: 3 ether}();
        uint256 idThis = market.requestBorrow(1 ether);
        vm.prank(other);
        uint256 idOther = market.requestBorrow(2 ether);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        market.executeBorrow(idThis);
        vm.prank(other);
        market.executeBorrow(idOther);
        require(market.collateralOf(address(this)) == 2 ether);
        require(market.collateralOf(other) == 3 ether);
        require(market.debtOf(address(this)) == 1 ether);
        require(market.debtOf(other) == 2 ether);
        require(market.totalCollateral() == 5 ether);
        require(market.totalDebt() == 3 ether);
    }
}
