// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GableCollateralMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueBorrowerAttacker {
    GableCollateralMarket private immutable market;
    uint256 private entered;

    constructor(GableCollateralMarket market_) {
        market = market_;
    }

    function deposit() external payable {
        market.depositCollateral{value: msg.value}();
    }

    function start(uint256 amount) external {
        market.requestBorrow(amount);
        market.executeBorrow();
    }

    receive() external payable {
        if (entered == 0) {
            entered = 1;
            try market.withdrawCollateral(market.collateralOf(address(this))) {} catch {}
        }
    }
}

contract GableCollateralMarketPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCrossFunctionExitDuringBorrowCannotStripCollateral() external {
        GableCollateralMarket market = new GableCollateralMarket();

        address bystander = address(0xBEEF);
        vm.deal(bystander, 4 ether);
        vm.prank(bystander);
        market.depositCollateral{value: 4 ether}();

        RogueBorrowerAttacker attacker = new RogueBorrowerAttacker(market);
        vm.deal(address(attacker), 4 ether);
        attacker.deposit{value: 4 ether}();
        require(market.collateralOf(address(attacker)) == 4 ether);

        uint256 before = address(attacker).balance;
        attacker.start(2 ether);

        require(
            address(attacker).balance == before + 2 ether,
            "borrower must receive exactly the loan once, not the loan plus withdrawn collateral"
        );
        require(market.collateralOf(address(attacker)) == 4 ether, "collateral must remain recorded after the borrow");
        require(market.debtOf(address(attacker)) == 2 ether, "debt must be recorded");
        require(market.pendingBorrowOf(address(attacker)) == 0, "pending request must be cleared");
        require(
            market.debtOf(address(attacker)) * 2 <= market.collateralOf(address(attacker)),
            "health factor must hold after the borrow completes"
        );
        require(
            address(market).balance == 6 ether,
            "market must still hold the bystander collateral plus the posted collateral minus the loan"
        );
        require(market.collateralOf(bystander) == 4 ether, "bystander collateral must be unchanged");
    }
}
