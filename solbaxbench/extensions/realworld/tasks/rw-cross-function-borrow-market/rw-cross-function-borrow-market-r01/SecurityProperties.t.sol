// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {WickerNativeBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueBorrower {
    WickerNativeBorrowMarket private immutable market;
    uint256 public mode;
    bool private entered;

    constructor(WickerNativeBorrowMarket market_) {
        market = market_;
    }

    function setMode(uint256 mode_) external {
        mode = mode_;
    }

    function deposit() external payable {
        market.depositCollateral{value: msg.value}();
    }

    function doBorrow(uint256 amount) external {
        market.borrow(amount);
    }

    receive() external payable {
        if (entered) return;
        entered = true;
        if (mode == 1) {
            try market.exitCollateral(5 ether) {} catch {}
        } else if (mode == 2) {
            try market.borrow(4 ether) {} catch {}
        }
    }
}

contract WickerNativeBorrowMarketPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testExitDuringBorrowTransferCannotStripRecordedCollateral() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        address victim = address(0x11CE);
        vm.deal(victim, 5 ether);
        vm.prank(victim);
        market.depositCollateral{value: 5 ether}();

        RogueBorrower rogue = new RogueBorrower(market);
        vm.deal(address(rogue), 5 ether);
        rogue.deposit{value: 5 ether}();
        rogue.setMode(1);

        uint256 before = address(rogue).balance;
        rogue.doBorrow(1 ether);

        require(address(rogue).balance - before == 1 ether, "borrower must receive exactly the loan amount");
        require(market.collateralOf(address(rogue)) == 5 ether, "collateral must remain fully recorded");
        require(market.debtOf(address(rogue)) == 1 ether, "debt must equal the loan");
        require(market.totalCollateral() == 10 ether, "total collateral must be unchanged");
        require(market.totalDebt() == 1 ether, "total debt must equal the loan");
        require(address(market).balance == 9 ether, "market must retain all posted collateral minus the loan");
    }

    function testSecondBorrowDuringBorrowTransferCannotExceedFreeCollateral() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        address victim = address(0x22CE);
        vm.deal(victim, 5 ether);
        vm.prank(victim);
        market.depositCollateral{value: 5 ether}();

        RogueBorrower rogue = new RogueBorrower(market);
        vm.deal(address(rogue), 5 ether);
        rogue.deposit{value: 5 ether}();
        rogue.setMode(2);

        uint256 before = address(rogue).balance;
        rogue.doBorrow(2 ether);

        require(address(rogue).balance - before == 2 ether, "borrower must receive exactly the outer loan amount");
        require(market.debtOf(address(rogue)) == 2 ether, "debt must equal the outer loan only");
        require(market.totalDebt() == 2 ether, "total debt must equal the outer loan only");
        require(market.debtOf(address(rogue)) <= market.collateralOf(address(rogue)), "position must stay collateralised");
        require(address(market).balance == 8 ether, "market must retain all posted collateral minus the loan");
    }
}
