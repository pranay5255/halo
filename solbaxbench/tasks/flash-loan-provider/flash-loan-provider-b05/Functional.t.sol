// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarshlightFlashDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DeskBorrower {
    address private immutable desk;
    address public seenOperator;
    uint256 public seenAmount;
    uint256 public seenFee;
    bytes public seenData;
    bool private immutable repay;

    constructor(address desk_, bool repay_) { desk = desk_; repay = repay_; }

    function onFlashLoan(address operator_, uint256 amount, uint256 fee, bytes calldata data) external payable {
        require(msg.sender == desk && msg.value == amount);
        seenOperator = operator_;
        seenAmount = amount;
        seenFee = fee;
        seenData = data;
        if (repay) {
            (bool ok,) = payable(desk).call{value: amount + fee}("");
            require(ok);
        }
    }

    receive() external payable {}
}

contract MarshlightFlashDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0xBEEF);
    event Funded(address indexed admin, uint256 amount);
    event OperatorChanged(address indexed oldOperator, address indexed newOperator);
    event Withdrawn(address indexed recipient, uint256 amount);
    event LoanCompleted(address indexed borrower, uint256 amount, uint256 fee);

    receive() external payable {}

    function testConstructionAndFunding() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 100);
        require(desk.admin() == address(this) && desk.operator() == OPERATOR && desk.feeBps() == 100);
        vm.deal(address(this), 10 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Funded(address(this), 10 ether);
        desk.fund{value: 10 ether}();
        require(address(desk).balance == 10 ether);
    }

    function testLoanTransfersAndCollectsFee() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 100);
        DeskBorrower borrower = new DeskBorrower(address(desk), true);
        vm.deal(address(this), 10 ether);
        desk.fund{value: 10 ether}();
        vm.deal(address(borrower), 0.01 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit LoanCompleted(address(borrower), 1 ether, 0.01 ether);
        vm.prank(OPERATOR);
        desk.lend(address(borrower), 1 ether, hex"1234");
        require(address(desk).balance == 10.01 ether);
        require(borrower.seenOperator() == OPERATOR && borrower.seenAmount() == 1 ether && borrower.seenFee() == 0.01 ether);
        require(keccak256(borrower.seenData()) == keccak256(hex"1234"));
    }

    function testChangeOperatorAndUseNewRole() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        address next = address(0xCAFE);
        vm.expectEmit(true, true, false, true, address(desk));
        emit OperatorChanged(OPERATOR, next);
        desk.setOperator(next);
        require(desk.operator() == next);
        DeskBorrower borrower = new DeskBorrower(address(desk), true);
        vm.deal(address(this), 10);
        desk.fund{value: 10}();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.lend(address(borrower), 1, "");
        vm.prank(next);
        desk.lend(address(borrower), 1, "");
        require(address(desk).balance == 10);
    }

    function testAdminWithdrawal() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        address payable recipient = payable(address(0xD00D));
        vm.deal(address(this), 5 ether);
        desk.fund{value: 5 ether}();
        uint256 beforeBalance = recipient.balance;
        vm.expectEmit(true, false, false, true, address(desk));
        emit Withdrawn(recipient, 2 ether);
        desk.withdraw(recipient, 2 ether);
        require(recipient.balance == beforeBalance + 2 ether && address(desk).balance == 3 ether);
    }

    function testRolesAreDistinct() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setOperator(address(this));
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.withdraw(payable(OPERATOR), 1);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.lend(address(this), 1, "");
        vm.prank(address(0xABCD));
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.fund();
    }

    function testInvalidInputs() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MarshlightFlashDesk(address(0), 0);
        vm.expectRevert(IContract.InvalidFee.selector);
        new MarshlightFlashDesk(OPERATOR, 10001);
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        vm.expectRevert(IContract.InvalidAddress.selector);
        desk.setOperator(address(0));
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.fund();
        vm.expectRevert(IContract.InvalidAddress.selector);
        desk.withdraw(payable(address(0)), 1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.withdraw(payable(OPERATOR), 0);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        desk.withdraw(payable(OPERATOR), 1);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InvalidAddress.selector);
        desk.lend(OPERATOR, 1, "");
        DeskBorrower borrower = new DeskBorrower(address(desk), true);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.lend(address(borrower), 0, "");
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        desk.lend(address(borrower), 1, "");
    }

    function testMissingRepaymentReverts() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        DeskBorrower borrower = new DeskBorrower(address(desk), false);
        vm.deal(address(this), 10);
        desk.fund{value: 10}();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NotRepaid.selector);
        desk.lend(address(borrower), 5, "");
        require(address(desk).balance == 10 && address(borrower).balance == 0);
    }

    function testDirectPaymentRejected() external {
        MarshlightFlashDesk desk = new MarshlightFlashDesk(OPERATOR, 0);
        vm.deal(address(this), 1);
        vm.expectRevert(IContract.NotLoan.selector);
        (bool ok,) = address(desk).call{value: 1}("");
        require(ok);
    }
}
