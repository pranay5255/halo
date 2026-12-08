// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CopperFernSharePool} from "../src/Submission.sol";

contract CopperFernSharePoolPropertiesTest {
    function testSupportedOperationsPreserveThePoolProperty() external {
        CopperFernSharePool ledger = new CopperFernSharePool();
        ledger.deposit(113, address(this));
        uint256 before = ledger.assetBalance();
        uint256 net = ledger.redeem(37);
        require(before - ledger.assetBalance() == net);
        require(net == 34 && ledger.assetBalance() == 79);
    }
}
