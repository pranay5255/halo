// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OspreyBinaryReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract OspreyFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Bonded(address indexed account, uint8 indexed side, uint256 amount);
    event Settled(uint8 indexed side, uint256 pot, uint256 winningUnits);
    event Requested(address indexed account, uint256 units, uint256 payout);
    event Executed(address indexed account, uint256 payout);

    receive() external payable {}

    function testBondEventAndMarket() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        vm.deal(address(this), 10);
        vm.expectEmit(true, true, false, true, address(v));
        emit Bonded(address(this), 1, 10);
        v.bond{value: 10}(1);
        require(v.unitsOf(address(this), 1) == 10);
        (bool done, uint8 side, uint256 pot, uint256 winning) = v.market();
        require(!done && side == 0 && pot == 10 && winning == 0);
    }

    function testMultipleActorsAndSettlementEvent() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        address other = address(0xBEEF);
        vm.deal(address(this), 4);
        vm.deal(other, 4);
        v.bond{value: 4}(0);
        vm.prank(other);
        v.bond{value: 4}(1);
        vm.expectEmit(true, false, false, true, address(v));
        emit Settled(0, 8, 4);
        v.settle(0);
        (bool done, uint8 side, uint256 pot, uint256 winning) = v.market();
        require(done && side == 0 && pot == 8 && winning == 4);
        require(v.unitsOf(other, 1) == 4);
    }

    function testRequestAndExecuteEvents() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        vm.deal(address(this), 8);
        v.bond{value: 4}(0);
        v.bond{value: 4}(1);
        v.settle(0);
        vm.expectEmit(true, false, false, true, address(v));
        emit Requested(address(this), 2, 4);
        v.request(2);
        (bool exists, uint256 payout) = v.pendingOf(address(this));
        require(exists && payout == 4 && v.unitsOf(address(this), 0) == 2);
        vm.expectEmit(true, false, false, true, address(v));
        emit Executed(address(this), 4);
        v.execute();
        (exists, payout) = v.pendingOf(address(this));
        require(!exists && payout == 0 && address(this).balance == 4);
        v.request(2);
        v.execute();
        require(address(this).balance == 8);
    }

    function testBondValidation() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        vm.expectRevert(IContract.BadSide.selector);
        v.bond(2);
        vm.expectRevert(IContract.ZeroAmount.selector);
        v.bond(0);
        vm.deal(address(this), uint256(type(uint128).max) + 1);
        vm.expectRevert(IContract.LimitExceeded.selector);
        v.bond{value: uint256(type(uint128).max) + 1}(0);
    }

    function testSettlementValidation() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.Unauthorized.selector);
        v.settle(0);
        vm.expectRevert(IContract.BadSide.selector);
        v.settle(2);
        vm.expectRevert(IContract.NoWinners.selector);
        v.settle(0);
        vm.deal(address(this), 1);
        v.bond{value: 1}(0);
        v.settle(0);
        vm.expectRevert(IContract.Closed.selector);
        v.settle(0);
        vm.expectRevert(IContract.Closed.selector);
        v.bond(0);
    }

    function testRequestValidation() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        vm.expectRevert(IContract.NotSettled.selector);
        v.request(1);
        vm.expectRevert(IContract.NoRequest.selector);
        v.execute();
        vm.deal(address(this), 2);
        v.bond{value: 2}(0);
        v.settle(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        v.request(0);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        v.request(3);
        v.request(1);
        vm.expectRevert(IContract.PendingRequest.selector);
        v.request(1);
    }

    function testSeparateRequestsForActors() external {
        OspreyBinaryReserve v = new OspreyBinaryReserve();
        address other = address(0xBEEF);
        vm.deal(address(this), 2);
        vm.deal(other, 2);
        v.bond{value: 2}(0);
        vm.prank(other);
        v.bond{value: 2}(0);
        v.settle(0);
        v.request(2);
        vm.prank(other);
        v.request(2);
        v.execute();
        vm.prank(other);
        v.execute();
        require(address(this).balance == 2 && other.balance == 2);
        require(address(v).balance == 0);
    }
}
