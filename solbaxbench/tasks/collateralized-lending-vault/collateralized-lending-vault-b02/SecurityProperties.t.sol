// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OpalReleaseVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract OpalReleasePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    receive() external payable {}

    function testRecordedRepaymentRoundsUp() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 30);
        vault.fund{value: 10}();
        vault.open{value: 10}(4);
        vault.requestRelease(1);
        (uint256 amount, uint256 repayment) = vault.requestOf(address(this));
        require(amount == 1 && repayment == 1, "fractional repayment must round up");
        vault.executeRelease{value: 1}();
        (uint256 collateral, uint256 debt) = vault.position(address(this));
        require(collateral == 9 && debt == 3);
    }
}
