// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AlderFlashStation} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract LoanOperator {
    AlderFlashStation private immutable station;
    uint256 private mode;

    constructor(AlderFlashStation station_) { station = station_; }
    receive() external payable {}

    function setMode(uint256 value) external { mode = value; }
    function borrow(uint256 amount) external { station.loan(amount); }

    function onFlashLoan(uint256 amount, uint256 fee) external payable {
        require(msg.sender == address(station));
        if (mode == 2) revert();
        if (mode == 0) {
            (bool ok,) = address(station).call{value: amount + fee}("");
            require(ok);
        }
    }
}

contract AlderFlashStationFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorSet(address indexed operator);
    event FeeSet(uint256 amount);
    event Funded(address indexed sender, uint256 amount);
    event LoanCompleted(address indexed operator, uint256 amount, uint256 fee);

    function testInitialSettingsAndAdminEvents() external {
        AlderFlashStation station = new AlderFlashStation();
        require(station.admin() == address(this));
        require(station.operator() == address(0));
        require(station.fee() == 0);
        address operator = address(0xBEEF);
        vm.expectEmit(true, false, false, true, address(station));
        emit OperatorSet(operator);
        station.setOperator(operator);
        vm.expectEmit(false, false, false, true, address(station));
        emit FeeSet(7);
        station.setFee(7);
        require(station.operator() == operator && station.fee() == 7);
        station.setOperator(address(0));
        require(station.operator() == address(0));
    }

    function testFundingByMultipleActors() external {
        AlderFlashStation station = new AlderFlashStation();
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 3 ether);
        vm.expectEmit(true, false, false, true, address(station));
        emit Funded(address(this), 2 ether);
        station.fund{value: 2 ether}();
        vm.prank(other);
        station.fund{value: 3 ether}();
        require(address(station).balance == 5 ether);
    }

    function testLoanRepaymentAndFeeEvent() external {
        AlderFlashStation station = new AlderFlashStation();
        LoanOperator borrower = new LoanOperator(station);
        station.setOperator(address(borrower));
        station.setFee(0.1 ether);
        vm.deal(address(this), 5 ether);
        station.fund{value: 5 ether}();
        vm.deal(address(borrower), 0.1 ether);
        vm.expectEmit(true, false, false, true, address(station));
        emit LoanCompleted(address(borrower), 2 ether, 0.1 ether);
        borrower.borrow(2 ether);
        require(address(station).balance == 5.1 ether);
        require(address(borrower).balance == 0);
    }

    function testUnauthorizedOperations() external {
        AlderFlashStation station = new AlderFlashStation();
        address other = address(0xBEEF);
        vm.prank(other);
        vm.expectRevert(IContract.Unauthorized.selector);
        station.setOperator(other);
        vm.prank(other);
        vm.expectRevert(IContract.Unauthorized.selector);
        station.setFee(1);
        vm.prank(other);
        vm.expectRevert(IContract.Unauthorized.selector);
        station.loan(1);
    }

    function testZeroAmountsAndInsufficientLiquidity() external {
        AlderFlashStation station = new AlderFlashStation();
        station.setOperator(address(this));
        vm.expectRevert(IContract.ZeroAmount.selector);
        station.fund();
        vm.expectRevert(IContract.ZeroAmount.selector);
        station.loan(0);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        station.loan(1);
    }

    function testUnderpaymentRollsBack() external {
        AlderFlashStation station = new AlderFlashStation();
        LoanOperator borrower = new LoanOperator(station);
        station.setOperator(address(borrower));
        borrower.setMode(1);
        vm.deal(address(this), 1 ether);
        station.fund{value: 1 ether}();
        vm.expectRevert(IContract.Underpaid.selector);
        borrower.borrow(1 ether);
        require(address(station).balance == 1 ether);
        require(address(borrower).balance == 0);
    }

    function testCallbackFailureRollsBack() external {
        AlderFlashStation station = new AlderFlashStation();
        LoanOperator borrower = new LoanOperator(station);
        station.setOperator(address(borrower));
        borrower.setMode(2);
        vm.deal(address(this), 1 ether);
        station.fund{value: 1 ether}();
        vm.expectRevert(IContract.CallbackFailed.selector);
        borrower.borrow(1 ether);
        require(address(station).balance == 1 ether);
    }

    function testPlainTransferAccepted() external {
        AlderFlashStation station = new AlderFlashStation();
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(station).call{value: 1 ether}("");
        require(ok && address(station).balance == 1 ether);
    }
}
