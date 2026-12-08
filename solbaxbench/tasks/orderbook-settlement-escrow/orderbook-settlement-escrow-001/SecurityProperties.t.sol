// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GalleryPrintSettlement} from "../src/Submission.sol";

contract GalleryPrintSettlementPropertiesTest {
    function testSupportedSettlementPreservesBookkeeping() external {
        GalleryPrintSettlement ledger = new GalleryPrintSettlement();
        ledger.open(0, 20, 3);
        ledger.open(1, 11, 5);
        ledger.deposit(100);
        ledger.fill(0, 4);
        require(ledger.remaining(0) == 16 && ledger.remaining(1) == 11);
    }
}
