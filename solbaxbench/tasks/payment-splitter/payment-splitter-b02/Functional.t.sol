// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverRequestSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 amount) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract PloverSplitterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant FIRST = address(0xA11CE);
    address private constant SECOND = address(0xB0B);

    event Requested(uint256 indexed id, address indexed payer, uint256 amount, uint256 firstAmount, uint256 secondAmount);
    event Executed(uint256 indexed id, uint256 firstAmount, uint256 secondAmount);
    event Withdrawn(address indexed recipient, uint256 amount);

    function testConfiguration() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 2500);
        (address first, address second, uint256 weight) = splitter.configuration();
        require(first == FIRST && second == SECOND && weight == 2500);
        require(splitter.creditOf(FIRST) == 0);
    }

    function testRequestRecordsAndEmits() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 2500);
        vm.deal(address(this), 10000);
        vm.expectEmit(true, true, false, true, address(splitter));
        emit Requested(1, address(this), 10000, 2500, 7500);
        uint256 id = splitter.request{value: 10000}();
        require(id == 1);
        (uint256 amount, uint256 first, uint256 second, bool executed) = splitter.requestInfo(id);
        require(amount == 10000 && first == 2500 && second == 7500 && !executed);
        require(splitter.creditOf(FIRST) == 0 && splitter.creditOf(SECOND) == 0);
    }

    function testExecuteByAnotherActor() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 2500);
        vm.deal(address(this), 20000);
        uint256 id = splitter.request{value: 20000}();
        address operator = address(0xCAFE);
        vm.expectEmit(true, false, false, true, address(splitter));
        emit Executed(id, 5000, 15000);
        vm.prank(operator);
        splitter.execute(id);
        require(splitter.creditOf(FIRST) == 5000 && splitter.creditOf(SECOND) == 15000);
        (, , , bool executed) = splitter.requestInfo(id);
        require(executed);
    }

    function testMultipleRequestsAndWithdrawals() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 5000);
        address payer = address(0xC0DE);
        vm.deal(payer, 30000);
        vm.prank(payer);
        uint256 a = splitter.request{value: 10000}();
        vm.prank(payer);
        uint256 b = splitter.request{value: 20000}();
        require(a == 1 && b == 2);
        splitter.execute(b);
        splitter.execute(a);
        vm.deal(FIRST, 0);
        vm.deal(SECOND, 0);
        vm.expectEmit(true, false, false, true, address(splitter));
        emit Withdrawn(FIRST, 15000);
        vm.prank(FIRST);
        splitter.withdraw();
        vm.prank(SECOND);
        splitter.withdraw();
        require(FIRST.balance == 15000 && SECOND.balance == 15000);
        require(splitter.creditOf(FIRST) == 0 && splitter.creditOf(SECOND) == 0);
        require(address(splitter).balance == 0);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PloverRequestSplitter(address(0), SECOND, 5000);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PloverRequestSplitter(FIRST, FIRST, 5000);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PloverRequestSplitter(FIRST, SECOND, 10000);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PloverRequestSplitter(FIRST, SECOND, 0);
    }

    function testZeroRequestAndUnknownId() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 5000);
        vm.expectRevert(IContract.ZeroAmount.selector);
        splitter.request();
        vm.expectRevert(IContract.UnknownRequest.selector);
        splitter.execute(0);
        vm.expectRevert(IContract.UnknownRequest.selector);
        splitter.requestInfo(1);
    }

    function testDuplicateExecutionAndEmptyWithdrawal() external {
        PloverRequestSplitter splitter = new PloverRequestSplitter(FIRST, SECOND, 5000);
        vm.deal(address(this), 10000);
        uint256 id = splitter.request{value: 10000}();
        splitter.execute(id);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        splitter.execute(id);
        vm.expectRevert(IContract.NoCredit.selector);
        splitter.withdraw();
        require(splitter.creditOf(FIRST) == 5000);
    }

    function testRejectedTransferPreservesCredit() external {
        RejectingRecipient recipient = new RejectingRecipient();
        PloverRequestSplitter splitter = new PloverRequestSplitter(address(recipient), SECOND, 5000);
        vm.deal(address(this), 10000);
        uint256 id = splitter.request{value: 10000}();
        splitter.execute(id);
        vm.expectRevert(IContract.TransferFailed.selector);
        recipient.take(splitter);
        require(splitter.creditOf(address(recipient)) == 5000);
        require(address(splitter).balance == 10000);
    }
}

contract RejectingRecipient {
    function take(PloverRequestSplitter splitter) external {
        splitter.withdraw();
    }
    receive() external payable { revert(); }
}
