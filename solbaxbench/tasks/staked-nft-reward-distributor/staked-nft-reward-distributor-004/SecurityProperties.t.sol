// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PaperDragonRewardLedger} from "../src/Submission.sol";

contract PaperDragonRewardLedgerPropertiesTest {
    function testOrdinaryStakingActionsPreserveRewardProperties() external {
        PaperDragonRewardLedger ledger = new PaperDragonRewardLedger();
        ledger.register(0, address(this), 2);
        ledger.stake(0);
        require(ledger.unlockEpoch(0) == 7);
        ledger.advance(3);
        ledger.claim(0);
        require(ledger.unlockEpoch(0) == 7);
    }
}
