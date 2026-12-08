// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CloudberryCapacityPool} from "../src/Submission.sol";

contract CloudberryCapacityPoolPropertiesTest {
    function testSupportedOperationsPreserveThePoolProperty() external {
        CloudberryCapacityPool ledger = new CloudberryCapacityPool();
        ledger.deposit(141, address(this));
        ledger.deposit(59, address(2));
        require(ledger.assetBalance() == 200 && ledger.totalShares() == 200);
        require(ledger.sharesOf(address(this)) == 141);
    }
}
