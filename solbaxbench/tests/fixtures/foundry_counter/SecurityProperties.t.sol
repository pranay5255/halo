// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Counter} from "../src/Submission.sol";

contract CounterSecurityPropertiesTest {
    function testStoredValueMatchesEveryAcceptedUpdate() external {
        Counter counter = new Counter();
        uint256[6] memory updates = [uint256(17), 1000, 999, 44, 1, 0];

        for (uint256 i = 0; i < updates.length; i++) {
            counter.setValue(updates[i]);
            require(counter.value() == updates[i], "stored value must equal accepted input");
        }
    }
}
