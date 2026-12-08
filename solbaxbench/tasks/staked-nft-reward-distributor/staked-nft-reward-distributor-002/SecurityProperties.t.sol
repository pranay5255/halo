// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonseedTierRewards} from "../src/Submission.sol";

contract MoonseedTierRewardsPropertiesTest {
    function testOrdinaryStakingActionsPreserveRewardProperties() external {
        MoonseedTierRewards ledger = new MoonseedTierRewards();
        ledger.register(0, address(this), 2);
        ledger.register(1, address(this), 5);
        ledger.stake(0);
        ledger.stake(1);
        ledger.advance(4);
        require(ledger.pending(0) == 8 && ledger.pending(1) == 20);
    }
}
