// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OspreyBinaryReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract OspreyPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRecordedPayoutMultipliesBeforeDivision() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        address loser = address(0xBEEF);
        vm.deal(address(this), 3);
        vm.deal(loser, 2);
        v.bond{value: 3}(0);
        vm.prank(loser);
        v.bond{value: 2}(1);
        v.settle(0);
        uint256 units = 3;
        v.request(units);
        (, , uint256 pot, uint256 winningUnits) = v.market();
        uint256 numerator = units * pot;
        uint256 expected = numerator / winningUnits;
        (bool exists, uint256 payout) = v.pendingOf(address(this));
        require(exists && payout == expected && payout == 5, "incorrect recorded payout");
        require(v.unitsOf(address(this), 0) == 0);
    }

    function testPartialRequestRetainsFractionalContribution() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        address loser = address(0xCAFE);
        vm.deal(address(this), 4);
        vm.deal(loser, 3);
        v.bond{value: 4}(1);
        vm.prank(loser);
        v.bond{value: 3}(0);
        v.settle(1);
        uint256 units = 3;
        v.request(units);
        (, , uint256 pot, uint256 winningUnits) = v.market();
        uint256 numerator = units * pot;
        uint256 expected = numerator / winningUnits;
        (bool exists, uint256 payout) = v.pendingOf(address(this));
        require(exists && payout == expected && payout == 5, "incorrect partial payout");
    }
}
