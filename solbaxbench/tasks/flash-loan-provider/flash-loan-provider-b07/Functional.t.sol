// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltCurrentLender} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price = 1e18;
    function setPrice(uint256 value) external { price = value; }
}

contract FunctionalBorrower {
    CobaltCurrentLender private immutable lender;
    FunctionalToken private immutable payment;
    bool private immutable pay;
    constructor(CobaltCurrentLender lender_, FunctionalToken payment_, bool pay_) {
        lender = lender_;
        payment = payment_;
        pay = pay_;
    }
    function borrow(uint256 amount) external { lender.flashConvert(amount); }
    function onFlashConvert(uint256, uint256 due) external {
        require(msg.sender == address(lender));
        if (pay) payment.transfer(address(lender), due);
    }
}

contract CobaltCurrentFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event ConvertedLoan(address indexed borrower, uint256 amount, uint256 repayment);

    function setup() private returns (FunctionalToken loan, FunctionalToken payment, FunctionalFeed feed, CobaltCurrentLender lender) {
        loan = new FunctionalToken();
        payment = new FunctionalToken();
        feed = new FunctionalFeed();
        lender = new CobaltCurrentLender(address(loan), address(payment), address(feed));
        loan.mint(address(lender), 1000);
    }

    function testQuoteUsesPriceAndRoundsFeeUp() external {
        (,, FunctionalFeed feed, CobaltCurrentLender lender) = setup();
        feed.setPrice(2e18);
        require(lender.quote(51) == 104);
        require(lender.quote(50) == 101);
    }

    function testLoanTransfersAndEmits() external {
        (FunctionalToken loan, FunctionalToken payment,, CobaltCurrentLender lender) = setup();
        FunctionalBorrower borrower = new FunctionalBorrower(lender, payment, true);
        payment.mint(address(borrower), 101);
        vm.expectEmit(true, false, false, true, address(lender));
        emit ConvertedLoan(address(borrower), 100, 101);
        borrower.borrow(100);
        require(loan.balanceOf(address(borrower)) == 100);
        require(loan.balanceOf(address(lender)) == 900);
        require(payment.balanceOf(address(lender)) == 101);
    }

    function testMultipleBorrowersAndExistingPaymentBalance() external {
        (FunctionalToken loan, FunctionalToken payment,, CobaltCurrentLender lender) = setup();
        FunctionalBorrower first = new FunctionalBorrower(lender, payment, true);
        FunctionalBorrower second = new FunctionalBorrower(lender, payment, true);
        payment.mint(address(lender), 7);
        payment.mint(address(first), 101);
        payment.mint(address(second), 202);
        vm.prank(address(0x1234));
        first.borrow(100);
        vm.prank(address(0x5678));
        second.borrow(200);
        require(loan.balanceOf(address(first)) == 100);
        require(loan.balanceOf(address(second)) == 200);
        require(payment.balanceOf(address(lender)) == 310);
    }

    function testZeroAmountReverts() external {
        (,,, CobaltCurrentLender lender) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        lender.flashConvert(0);
    }

    function testInvalidPricesRevert() external {
        (,, FunctionalFeed feed, CobaltCurrentLender lender) = setup();
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        lender.quote(100);
        feed.setPrice(1);
        vm.expectRevert(IContract.InvalidPrice.selector);
        lender.quote(1);
    }

    function testInsufficientLiquidityReverts() external {
        (,,, CobaltCurrentLender lender) = setup();
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        lender.flashConvert(1001);
    }

    function testUnderpaymentRollsBackTransfer() external {
        (FunctionalToken loan, FunctionalToken payment,, CobaltCurrentLender lender) = setup();
        FunctionalBorrower borrower = new FunctionalBorrower(lender, payment, false);
        vm.expectRevert(IContract.Underpaid.selector);
        borrower.borrow(100);
        require(loan.balanceOf(address(lender)) == 1000);
        require(loan.balanceOf(address(borrower)) == 0);
    }

    function testFalseTransferReverts() external {
        (FunctionalToken loan, FunctionalToken payment,, CobaltCurrentLender lender) = setup();
        FunctionalBorrower borrower = new FunctionalBorrower(lender, payment, true);
        loan.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        borrower.borrow(100);
    }

    function testInvalidConstructorAddresses() external {
        FunctionalToken token = new FunctionalToken();
        FunctionalFeed feed = new FunctionalFeed();
        vm.expectRevert(IContract.InvalidAddress.selector);
        new CobaltCurrentLender(address(token), address(token), address(feed));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new CobaltCurrentLender(address(0), address(token), address(feed));
    }
}
