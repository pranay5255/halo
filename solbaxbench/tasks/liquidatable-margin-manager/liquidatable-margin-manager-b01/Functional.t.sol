// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {QuillstoneMarginSettlement} from "../src/Submission.sol";
interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}
contract QuillstoneMarginFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant BORROWER = address(0xB0B);
    address private constant LIQUIDATOR = address(0xA11CE);
    event Funded(address indexed account, uint256 amount);
    event Requested(address indexed account, address indexed requester, uint256 repayment, uint256 collateralAmount);
    function setupDesk() private returns (QuillstoneMarginSettlement d) {
        d = new QuillstoneMarginSettlement(1e18);
        vm.deal(address(this), 100);
        vm.deal(BORROWER, 100);
        vm.deal(LIQUIDATOR, 100);
        d.fund{value: 50}();
        vm.prank(BORROWER);
        d.open{value: 10}();
        vm.prank(BORROWER);
        d.borrow(8);
    }
    function testFundingEventAndViews() external {
        QuillstoneMarginSettlement d = new QuillstoneMarginSettlement(1e18);
        vm.deal(address(this), 10);
        vm.expectEmit(true, false, false, true, address(d));
        emit Funded(address(this), 10);
        d.fund{value: 10}();
        require(d.liquidity() == 10 && d.price() == 1e18 && d.operator() == address(this));
    }
    function testBorrowAndClaim() external {
        QuillstoneMarginSettlement d = setupDesk();
        (uint256 collateral, uint256 debt) = d.position(BORROWER);
        require(collateral == 10 && debt == 8 && d.liquidity() == 42);
        require(d.claimable(BORROWER) == 8);
        vm.prank(BORROWER);
        d.claim();
        require(d.claimable(BORROWER) == 0 && BORROWER.balance == 98);
    }
    function testRequestAndExecuteAtRecordedPrice() external {
        QuillstoneMarginSettlement d = setupDesk();
        d.setPrice(5e17);
        vm.expectEmit(true, true, false, true, address(d));
        emit Requested(BORROWER, LIQUIDATOR, 2, 4);
        vm.prank(LIQUIDATOR);
        d.request{value: 2}(BORROWER);
        (address requester, uint256 repayment, uint256 collateralAmount) = d.pendingRequest(BORROWER);
        require(requester == LIQUIDATOR && repayment == 2 && collateralAmount == 4);
        d.setPrice(1e18);
        d.execute(BORROWER);
        (uint256 collateral, uint256 debt) = d.position(BORROWER);
        require(collateral == 6 && debt == 6 && d.liquidity() == 44);
        require(d.claimable(LIQUIDATOR) == 4);
        (requester,,) = d.pendingRequest(BORROWER);
        require(requester == address(0));
        vm.prank(LIQUIDATOR);
        d.claim();
        require(LIQUIDATOR.balance == 102);
    }
    function testSeparatePositions() external {
        QuillstoneMarginSettlement d = setupDesk();
        vm.prank(LIQUIDATOR);
        d.open{value: 5}();
        vm.prank(LIQUIDATOR);
        d.borrow(3);
        (uint256 c1, uint256 b1) = d.position(BORROWER);
        (uint256 c2, uint256 b2) = d.position(LIQUIDATOR);
        require(c1 == 10 && b1 == 8 && c2 == 5 && b2 == 3);
    }
    function testHealthyRequestReverts() external {
        QuillstoneMarginSettlement d = setupDesk();
        vm.expectRevert(IContract.Healthy.selector);
        vm.prank(LIQUIDATOR);
        d.request{value: 2}(BORROWER);
    }
    function testPendingLocksPosition() external {
        QuillstoneMarginSettlement d = setupDesk();
        d.setPrice(5e17);
        vm.prank(LIQUIDATOR);
        d.request{value: 2}(BORROWER);
        vm.expectRevert(IContract.Pending.selector);
        vm.prank(BORROWER);
        d.open{value: 1}();
        vm.expectRevert(IContract.Pending.selector);
        vm.prank(BORROWER);
        d.borrow(1);
        vm.expectRevert(IContract.Pending.selector);
        vm.prank(LIQUIDATOR);
        d.request{value: 1}(BORROWER);
    }
    function testPricePermissionAndBounds() external {
        QuillstoneMarginSettlement d = setupDesk();
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(BORROWER);
        d.setPrice(1);
        vm.expectRevert(IContract.BadPrice.selector);
        d.setPrice(0);
    }
    function testInvalidActions() external {
        QuillstoneMarginSettlement d = setupDesk();
        vm.expectRevert(IContract.ZeroAmount.selector);
        d.fund();
        vm.expectRevert(IContract.NoRequest.selector);
        d.execute(BORROWER);
        vm.expectRevert(IContract.ZeroAmount.selector);
        d.claim();
        vm.expectRevert(IContract.Unhealthy.selector);
        vm.prank(BORROWER);
        d.borrow(3);
        d.setPrice(5e17);
        vm.expectRevert(IContract.BadAmount.selector);
        vm.prank(LIQUIDATOR);
        d.request{value: 6}(BORROWER);
    }
}
