// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AlderFlashStation} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract NestedLoanOperator {
    AlderFlashStation private immutable station;
    bool private entered;
    bool public nestedSucceeded;
    bytes4 public nestedError;

    constructor(AlderFlashStation station_) { station = station_; }

    function borrow() external { station.loan(1 ether); }

    function onFlashLoan(uint256 amount, uint256 fee) external payable {
        require(msg.sender == address(station));
        if (!entered) {
            entered = true;
            try station.loan(1 ether) {
                nestedSucceeded = true;
            } catch (bytes memory reason) {
                if (reason.length >= 4) nestedError = bytes4(reason);
            }
        }
        (bool ok,) = address(station).call{value: amount + fee}("");
        require(ok);
    }
}

contract AlderFlashStationPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOutstandingLoanCannotBeNested() external {
        AlderFlashStation station = new AlderFlashStation();
        NestedLoanOperator operator = new NestedLoanOperator(station);
        station.setOperator(address(operator));
        vm.deal(address(this), 3 ether);
        station.fund{value: 3 ether}();
        operator.borrow();
        require(!operator.nestedSucceeded(), "nested loan succeeded");
        require(operator.nestedError() == IContract.LoanActive.selector, "wrong rejection");
        require(address(station).balance == 3 ether);
    }
}
