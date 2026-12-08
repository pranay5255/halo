// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MosslightMuralApprovals} from "../src/Submission.sol";

contract MosslightMuralApprovalsPropertiesTest {
    function testAvailableAmountMatchesReceiptAndNeighbors() external {
        MosslightMuralApprovals ledger = new MosslightMuralApprovals(address(this));
        ledger.approve(1);
        uint256 quote = ledger.available(1);
        require(quote == 29);
        require(ledger.collect(1) == quote);
        require(ledger.totalCollected() == quote && ledger.available(1) == 0);
        require(ledger.status(2) == 0);
    }
}
