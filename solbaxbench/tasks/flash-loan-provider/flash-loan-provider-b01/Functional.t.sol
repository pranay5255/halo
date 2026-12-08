// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CoralRequestLoanPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract LoanBorrower {
    IContract private immutable pool;
    uint256 private mode;
    uint256 public seenAmount;
    uint256 public seenFee;

    constructor(IContract pool_) { pool = pool_; }
    receive() external payable {}
    function ask(uint256 amount) external { pool.request(amount); }
    function run(uint256 mode_) external { mode = mode_; pool.execute(); }
    function onLoan(uint256 amount, uint256 fee) external payable {
        require(msg.sender == address(pool));
        if (mode == 1) revert();
        seenAmount = amount;
        seenFee = fee;
        if (mode != 2) pool.repay{value: amount + fee}();
    }
}

contract CoralRequestLoanPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Funded(address indexed sender, uint256 amount);
    event Requested(address indexed borrower, uint256 amount);
    event Executed(address indexed borrower, uint256 amount, uint256 fee);
    event Repaid(address indexed sender, uint256 amount);

    function testFundingAndEvent() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Funded(address(this), 5 ether);
        pool.fund{value: 5 ether}();
        require(address(pool).balance == 5 ether);
    }

    function testRequestsForSeparateActors() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Requested(alice, 101);
        vm.prank(alice);
        pool.request(101);
        vm.prank(bob);
        pool.request(200);
        require(pool.pending(alice) == 101 && pool.pending(bob) == 200);
    }

    function testExecuteAndRoundedFee() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        LoanBorrower borrower = new LoanBorrower(IContract(address(pool)));
        vm.deal(address(this), 1000);
        pool.fund{value: 500}();
        vm.deal(address(borrower), 2);
        borrower.ask(101);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Executed(address(borrower), 101, 2);
        borrower.run(0);
        require(borrower.seenAmount() == 101 && borrower.seenFee() == 2);
        require(pool.pending(address(borrower)) == 0);
        require(address(pool).balance == 502);
    }

    function testRepayEventAndZeroValue() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        vm.expectEmit(true, false, false, true, address(pool));
        emit Repaid(address(this), 0);
        pool.repay();
        vm.deal(address(this), 7);
        pool.repay{value: 7}();
        require(address(pool).balance == 7);
    }

    function testZeroAmountsRevert() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.fund();
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.request(0);
    }

    function testDuplicateAndMissingRequestRevert() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        vm.expectRevert(IContract.NoRequest.selector);
        pool.execute();
        pool.request(10);
        vm.expectRevert(IContract.PendingRequest.selector);
        pool.request(20);
        require(pool.pending(address(this)) == 10);
    }

    function testInsufficientLiquidityPreservesRequest() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        pool.request(10);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        pool.execute();
        require(pool.pending(address(this)) == 10);
    }

    function testCallbackFailurePreservesRequest() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        LoanBorrower borrower = new LoanBorrower(IContract(address(pool)));
        vm.deal(address(this), 100);
        pool.fund{value: 100}();
        borrower.ask(50);
        vm.expectRevert(IContract.CallbackFailed.selector);
        borrower.run(1);
        require(pool.pending(address(borrower)) == 50);
        require(address(pool).balance == 100);
    }

    function testShortfallPreservesRequest() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        LoanBorrower borrower = new LoanBorrower(IContract(address(pool)));
        vm.deal(address(this), 100);
        pool.fund{value: 100}();
        borrower.ask(50);
        vm.expectRevert(IContract.Shortfall.selector);
        borrower.run(2);
        require(pool.pending(address(borrower)) == 50);
        require(address(pool).balance == 100);
    }
}
