// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverRequestSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 amount) external;
    function prank(address sender) external;
}

contract PloverSplitterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRecordedSharesRetainSubDenominatorPrecision() external {
        address first = address(0xA11CE);
        address second = address(0xB0B);
        PloverRequestSplitter splitter = new PloverRequestSplitter(first, second, 3333);
        vm.deal(address(this), 19999);
        uint256 id = splitter.request{value: 19999}();
        (uint256 amount, uint256 a, uint256 b, bool executed) = splitter.requestInfo(id);
        require(amount == 19999 && a == 6665 && b == 13334 && !executed, "incorrect recorded shares");
        splitter.execute(id);
        require(splitter.creditOf(first) == 6665 && splitter.creditOf(second) == 13334, "incorrect credits");
    }

    function testSmallIndependentPaymentsAreAllocated() external {
        address first = address(0xA11CE);
        address second = address(0xB0B);
        PloverRequestSplitter splitter = new PloverRequestSplitter(first, second, 5000);
        vm.deal(address(this), 18);
        uint256 a = splitter.request{value: 9}();
        uint256 b = splitter.request{value: 9}();
        splitter.execute(a);
        splitter.execute(b);
        require(splitter.creditOf(first) == 8, "first share lost precision");
        require(splitter.creditOf(second) == 10, "second share incorrect");
    }
}
