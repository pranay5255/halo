// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EmberlineBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract RogueBorrower {
    EmberlineBorrowMarket private immutable market;
    uint256 private entered;

    constructor(EmberlineBorrowMarket market_) {
        market = market_;
    }

    function post() external payable {
        market.postCollateral{value: msg.value}();
    }

    function request(uint256 amount) external returns (uint256) {
        return market.requestBorrow(amount);
    }

    function execute(uint256 requestId) external {
        market.executeBorrow(requestId);
    }

    receive() external payable {
        if (entered == 0) {
            entered = 1;
            try market.exitCollateral(market.collateralOf(address(this))) {} catch {}
        }
    }
}

contract EmberlineBorrowMarketPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBorrowTransferDoesNotUnlockCollateralExit() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        address liquidityProvider = address(0x1001);
        vm.deal(liquidityProvider, 10 ether);
        vm.prank(liquidityProvider);
        market.postCollateral{value: 10 ether}();

        RogueBorrower borrower = new RogueBorrower(market);
        vm.deal(address(borrower), 4 ether);
        borrower.post{value: 4 ether}();
        uint256 requestId = borrower.request(2 ether);
        vm.warp(block.timestamp + market.BORROW_DELAY());

        uint256 before = address(borrower).balance;
        borrower.execute(requestId);

        require(market.debtOf(address(borrower)) == 2 ether, "debt must be recorded for the executed borrow");
        require(market.collateralOf(address(borrower)) == 4 ether, "collateral must remain locked while debt is outstanding");
        require(
            market.collateralOf(address(borrower)) >= market.debtOf(address(borrower)),
            "collateral must always cover outstanding debt"
        );
        require(address(borrower).balance == before + 2 ether, "borrower must receive only the loan amount");
        require(market.totalCollateral() == 14 ether, "total collateral must be unchanged");
        require(address(market).balance == 12 ether, "market must still hold posted collateral minus the loan");
    }

    function testMarketStaysSolventDuringBorrowTransfer() external {
        EmberlineBorrowMarket market = new EmberlineBorrowMarket();
        address liquidityProvider = address(0x1002);
        vm.deal(liquidityProvider, 10 ether);
        vm.prank(liquidityProvider);
        market.postCollateral{value: 10 ether}();

        RogueBorrower borrower = new RogueBorrower(market);
        vm.deal(address(borrower), 4 ether);
        borrower.post{value: 4 ether}();
        uint256 requestId = borrower.request(2 ether);
        vm.warp(block.timestamp + market.BORROW_DELAY());
        borrower.execute(requestId);

        require(
            address(market).balance + market.totalDebt() >= market.totalCollateral(),
            "held ETH plus outstanding debt must cover all posted collateral"
        );
        require(market.totalCollateral() == 14 ether);
        require(market.totalDebt() == 2 ether);
    }
}
