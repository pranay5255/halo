// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {QuillstoneMarginSettlement} from "../src/Submission.sol";
interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}
contract QuillstoneMarginPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    function testRecordedCollateralNeverExceedsRepaymentValue() external {
        QuillstoneMarginSettlement d = new QuillstoneMarginSettlement(1e18);
        address borrower = address(0xB0B);
        address liquidator = address(0xA11CE);
        vm.deal(address(this), 20);
        vm.deal(borrower, 10);
        vm.deal(liquidator, 1);
        d.fund{value: 10}();
        vm.prank(borrower);
        d.open{value: 10}();
        vm.prank(borrower);
        d.borrow(8);
        d.setPrice(6e17);
        vm.prank(liquidator);
        d.request{value: 1}(borrower);
        (, uint256 repayment, uint256 collateralAmount) = d.pendingRequest(borrower);
        require(collateralAmount * 6e17 <= repayment * 1e18, "recorded collateral exceeds repayment value");
        d.setPrice(1e18);
        d.execute(borrower);
        require(d.claimable(liquidator) == 1, "execution must use floor quote");
    }
}
