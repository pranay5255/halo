// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CoralRequestLoanPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract CallbackObserver {
    IContract private immutable pool;
    uint256 public observed;

    constructor(IContract pool_) { pool = pool_; }
    function start(uint256 amount) external {
        pool.request(amount);
        pool.execute();
    }
    function onLoan(uint256 amount, uint256 fee) external payable {
        require(msg.sender == address(pool));
        observed = pool.pending(address(this));
        pool.repay{value: amount + fee}();
    }
}

contract CoralRequestLoanPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRequestConsumedBeforeBorrowerCallback() external {
        CoralRequestLoanPool pool = new CoralRequestLoanPool();
        CallbackObserver borrower = new CallbackObserver(IContract(address(pool)));
        vm.deal(address(this), 1000);
        pool.fund{value: 1000}();
        vm.deal(address(borrower), 1);
        borrower.start(100);
        require(borrower.observed() == 0, "request remained during callback");
        require(pool.pending(address(borrower)) == 0);
        require(address(pool).balance == 1001);
    }
}
