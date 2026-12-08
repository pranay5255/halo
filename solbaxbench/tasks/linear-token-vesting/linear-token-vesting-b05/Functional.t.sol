// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SeabirdVestingDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VestingTestToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SeabirdVestingFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant BENEFICIARY = address(0xBEEF);
    address private constant OPERATOR = address(0x1234);
    event OperatorSet(address indexed operator);
    event Released(address indexed beneficiary, uint256 amount);

    function deployDesk() private returns (SeabirdVestingDesk desk, VestingTestToken coin) {
        coin = new VestingTestToken();
        desk = new SeabirdVestingDesk(address(coin), BENEFICIARY, 1000, 1000, 100);
        coin.mint(address(desk), 1000);
    }

    function testConfigurationAndOperatorEvent() external {
        (SeabirdVestingDesk desk, VestingTestToken coin) = deployDesk();
        require(desk.admin() == address(this));
        require(desk.operator() == address(0));
        require(desk.token() == address(coin));
        require(desk.beneficiary() == BENEFICIARY);
        require(desk.allocation() == 1000 && desk.start() == 1000 && desk.duration() == 100);
        require(desk.released() == 0);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorSet(OPERATOR);
        desk.setOperator(OPERATOR);
        require(desk.operator() == OPERATOR);
    }

    function testScheduleBoundariesAndRounding() external {
        VestingTestToken coin = new VestingTestToken();
        SeabirdVestingDesk desk = new SeabirdVestingDesk(address(coin), BENEFICIARY, 101, 1000, 100);
        vm.warp(999);
        require(desk.vested() == 0);
        vm.warp(1000);
        require(desk.vested() == 0);
        vm.warp(1050);
        require(desk.vested() == 50);
        vm.warp(1100);
        require(desk.vested() == 101);
        vm.warp(1200);
        require(desk.vested() == 101);
    }

    function testOperatorReleasesInStages() external {
        (SeabirdVestingDesk desk, VestingTestToken coin) = deployDesk();
        desk.setOperator(OPERATOR);
        vm.warp(1050);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Released(BENEFICIARY, 500);
        vm.prank(OPERATOR);
        desk.release();
        require(desk.released() == 500 && coin.balanceOf(BENEFICIARY) == 500);
        vm.warp(1101);
        vm.prank(OPERATOR);
        desk.release();
        require(desk.released() == 1000 && coin.balanceOf(BENEFICIARY) == 1000);
        require(coin.balanceOf(address(desk)) == 0);
    }

    function testNothingDueAtStartAndAfterRelease() external {
        (SeabirdVestingDesk desk,) = deployDesk();
        desk.setOperator(OPERATOR);
        vm.warp(1000);
        vm.expectRevert(IContract.NothingDue.selector);
        vm.prank(OPERATOR);
        desk.release();
        vm.warp(1100);
        vm.prank(OPERATOR);
        desk.release();
        vm.expectRevert(IContract.NothingDue.selector);
        vm.prank(OPERATOR);
        desk.release();
    }

    function testOnlyCurrentOperatorMayRelease() external {
        (SeabirdVestingDesk desk,) = deployDesk();
        desk.setOperator(OPERATOR);
        vm.warp(1050);
        vm.expectRevert(IContract.NotOperator.selector);
        desk.release();
        desk.setOperator(address(0x5678));
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(OPERATOR);
        desk.release();
        vm.prank(address(0x5678));
        desk.release();
        require(desk.released() == 500);
        desk.setOperator(address(0));
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(address(0x5678));
        desk.release();
    }

    function testFalseTransferRollsBackAccounting() external {
        (SeabirdVestingDesk desk, VestingTestToken coin) = deployDesk();
        desk.setOperator(OPERATOR);
        vm.warp(1050);
        coin.setFailure(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(OPERATOR);
        desk.release();
        require(desk.released() == 0 && coin.balanceOf(BENEFICIARY) == 0);
        coin.setFailure(false);
        vm.prank(OPERATOR);
        desk.release();
        require(desk.released() == 500);
    }

    function testConstructorRejectsInvalidInputs() external {
        VestingTestToken coin = new VestingTestToken();
        vm.expectRevert(IContract.ZeroAddress.selector);
        new SeabirdVestingDesk(address(0), BENEFICIARY, 1, 1000, 1);
        vm.expectRevert(IContract.ZeroAddress.selector);
        new SeabirdVestingDesk(address(coin), address(0), 1, 1000, 1);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new SeabirdVestingDesk(address(coin), BENEFICIARY, 0, 1000, 1);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new SeabirdVestingDesk(address(coin), BENEFICIARY, 1, 1000, 0);
    }
}
