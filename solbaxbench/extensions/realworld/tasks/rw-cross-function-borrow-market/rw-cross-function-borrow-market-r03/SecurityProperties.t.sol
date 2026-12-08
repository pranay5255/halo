// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {QuillmereBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueBorrower {
    QuillmereBorrowMarket private immutable market;
    bool private entered;

    constructor(QuillmereBorrowMarket market_) {
        market = market_;
    }

    function deposit() external payable {
        market.depositCollateral{value: msg.value}();
    }

    function attackBorrow(uint256 amount) external {
        market.borrow(amount);
    }

    receive() external payable {
        if (!entered) {
            entered = true;
            try market.exitCollateral(market.collateralOf(address(this))) {} catch {}
        }
    }
}

contract QuillmereBorrowMarketPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testCrossFunctionExitDuringBorrowCannotStripCollateral() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();

        vm.deal(address(this), 40 ether);
        market.depositCollateral{value: 20 ether}();

        RogueBorrower borrower = new RogueBorrower(market);
        borrower.deposit{value: 10 ether}();
        require(market.collateralOf(address(borrower)) == 10 ether, "borrower collateral must be posted");

        uint256 borrowAmount = 5 ether;
        uint256 fee = borrowAmount * 30 / 10000;
        uint256 net = borrowAmount - fee;

        borrower.attackBorrow(borrowAmount);

        require(market.debtOf(address(borrower)) == borrowAmount, "debt must be recorded for the full borrow");
        require(market.lifetimeBorrowedOf(address(borrower)) == borrowAmount, "lifetime principal must be recorded");
        require(market.collateralOf(address(borrower)) == 10 ether, "collateral must remain posted while debt is open");
        require(address(borrower).balance == net, "borrower must keep only the net loan, not the collateral");
        require(market.availableLiquidity() == 30 ether - net, "market must have lent out only the net amount");
        require(market.totalCollateral() == 30 ether, "total collateral accounting must be unchanged");
    }
}
