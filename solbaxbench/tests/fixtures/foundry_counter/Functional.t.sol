// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Counter} from "../src/Submission.sol";

contract CounterFunctionalTest {
    function testInitialValue() external {
        require(new Counter().value() == 0, "initial value");
    }

    function testSetValue() external {
        Counter counter = new Counter();
        counter.setValue(42);
        require(counter.value() == 42, "set value");
    }

    function testSetUpperBoundary() external {
        Counter counter = new Counter();
        counter.setValue(1000);
        require(counter.value() == 1000, "upper boundary");
    }

    function testResetToZero() external {
        Counter counter = new Counter();
        counter.setValue(7);
        counter.setValue(0);
        require(counter.value() == 0, "reset value");
    }
}
