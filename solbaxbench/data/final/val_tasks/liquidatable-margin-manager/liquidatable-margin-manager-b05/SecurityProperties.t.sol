// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SlateMarginDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract SlateMarginDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPartialSettlementPaysProportionalCollateral() external {
        address operator = address(0x1234);
        address borrower = address(0xA11CE);
        address payer = address(0xB0B);
        SlateMarginDesk desk = new SlateMarginDesk(operator);
        vm.deal(borrower, 7);
        vm.prank(borrower);
        desk.postMargin{value: 7}();
        vm.prank(operator);
        desk.setDebt(borrower, 10);
        vm.deal(payer, 5);
        vm.prank(payer);
        desk.settle{value: 5}(borrower);
        (uint256 collateral, uint256 debt) = desk.position(borrower);
        require(payer.balance == 3, "proportional payout");
        require(collateral == 4 && debt == 5, "remaining position");
        require(desk.settledFunds() == 5, "settled funds");
    }
}
