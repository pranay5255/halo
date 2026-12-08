// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardBasketSharePool} from "../src/Submission.sol";

contract OrchardBasketSharePoolPropertiesTest {
    function testSupportedOperationsPreserveThePoolProperty() external {
        OrchardBasketSharePool ledger = new OrchardBasketSharePool();
        ledger.deposit(24, address(this));
        ledger.deposit(13, address(2));
        ledger.redeem(5);
        require(ledger.totalShares() == ledger.sharesOf(address(this)) + ledger.sharesOf(address(2)));
        require(ledger.sharesOf(address(2)) == 13);
    }
}
