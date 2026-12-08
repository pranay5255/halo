// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternCollectibleRewards} from "../src/Submission.sol";

contract LanternCollectibleRewardsPropertiesTest {
    function testOrdinaryStakingActionsPreserveRewardProperties() external {
        LanternCollectibleRewards ledger = new LanternCollectibleRewards();
        ledger.register(0, address(this), 2);
        ledger.register(1, address(this), 3);
        ledger.stake(0);
        ledger.stake(1);
        ledger.advance(6);
        ledger.unstake(0);
        require(ledger.active(1) && ledger.ownerOf(1) == address(this));
        require(ledger.pending(1) == 18);
    }
}
