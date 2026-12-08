// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternSavingsShareFund} from "../src/Submission.sol";

contract LanternSavingsShareFundPropertiesTest {
    function testSupportedOperationsPreserveThePoolProperty() external {
        LanternSavingsShareFund ledger = new LanternSavingsShareFund();
        ledger.deposit(40, address(this));
        ledger.creditYield(9);
        require(ledger.totalShares() == 40 && ledger.sharesOf(address(this)) == 40);
        require(ledger.assetBalance() == 49);
    }
}
