// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ClockworkRoundRewards} from "../src/Submission.sol";

contract ClockworkRoundRewardsPropertiesTest {
    function testOrdinaryStakingActionsPreserveRewardProperties() external {
        ClockworkRoundRewards ledger = new ClockworkRoundRewards();
        ledger.register(0, address(this), 2);
        ledger.stake(0);
        ledger.advance(3);
        require(ledger.claim(0) == 6);
        ledger.advance(4);
        require(ledger.pending(0) == 2 && ledger.claim(0) == 2);
    }
}
