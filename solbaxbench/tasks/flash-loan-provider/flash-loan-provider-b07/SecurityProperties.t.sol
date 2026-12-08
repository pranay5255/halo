// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltCurrentLender} from "../src/Submission.sol";

interface Vm {}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1e18; }
}

contract NestedBorrower {
    IContract private immutable lender;
    PropertyToken private immutable payment;
    bool private nested;
    constructor(IContract lender_, PropertyToken payment_) {
        lender = lender_;
        payment = payment_;
    }
    function borrow() external { lender.flashConvert(100); }
    function onFlashConvert(uint256, uint256 due) external {
        require(msg.sender == address(lender));
        if (!nested) {
            nested = true;
            try lender.flashConvert(100) {
                return;
            } catch {
                payment.transfer(address(lender), due);
            }
        } else {
            payment.transfer(address(lender), due);
        }
    }
}

contract CobaltCurrentPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnePaymentCannotSettleTwoLoans() external {
        PropertyToken loan = new PropertyToken();
        PropertyToken payment = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        CobaltCurrentLender lender = new CobaltCurrentLender(address(loan), address(payment), address(feed));
        NestedBorrower borrower = new NestedBorrower(IContract(address(lender)), payment);
        loan.mint(address(lender), 200);
        payment.mint(address(borrower), 101);
        borrower.borrow();
        require(payment.balanceOf(address(lender)) == 101, "payment mismatch");
        require(loan.balanceOf(address(borrower)) <= 100, "one payment settled multiple loans");
        require(loan.balanceOf(address(lender)) >= 100, "excess loan assets delivered");
    }
}
