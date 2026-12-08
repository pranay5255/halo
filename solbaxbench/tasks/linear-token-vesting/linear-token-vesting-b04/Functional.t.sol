// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SolsticeTokenVesting} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external { allowance[msg.sender][spender] = amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SolsticeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0xB0B);
    address private constant BENEFICIARY = address(0xCAFE);
    event Funded(address indexed admin, uint256 amount);
    event Released(address indexed beneficiary, uint256 amount, uint256 cumulative);

    function setupSchedule() private returns (FunctionalToken t, SolsticeTokenVesting v) {
        t = new FunctionalToken();
        v = new SolsticeTokenVesting(address(t), OPERATOR, BENEFICIARY, 1000, 100, 1000);
        t.mint(address(this), 1000);
        t.approve(address(v), 1000);
    }

    function testConfigurationAndFundingEvent() external {
        (FunctionalToken t, SolsticeTokenVesting v) = setupSchedule();
        require(v.admin() == address(this) && v.operator() == OPERATOR);
        require(v.token() == address(t) && v.beneficiary() == BENEFICIARY);
        require(v.start() == 1000 && v.duration() == 100 && v.allocation() == 1000);
        require(!v.funded() && v.released() == 0);
        vm.expectEmit(true, false, false, true, address(v));
        emit Funded(address(this), 1000);
        v.fund();
        require(v.funded() && t.balanceOf(address(v)) == 1000);
    }

    function testReleaseAtIntervalsAndEnd() external {
        (FunctionalToken t, SolsticeTokenVesting v) = setupSchedule();
        v.fund();
        vm.warp(1050);
        require(v.vested() == 500);
        vm.expectEmit(true, false, false, true, address(v));
        emit Released(BENEFICIARY, 500, 500);
        vm.prank(OPERATOR);
        v.release();
        require(v.released() == 500 && t.balanceOf(BENEFICIARY) == 500);
        vm.warp(1101);
        vm.prank(OPERATOR);
        v.release();
        require(v.released() == 1000 && t.balanceOf(BENEFICIARY) == 1000);
        require(t.balanceOf(address(v)) == 0);
    }

    function testScheduleBoundariesWithoutFunding() external {
        (, SolsticeTokenVesting v) = setupSchedule();
        vm.warp(999);
        require(v.vested() == 0);
        vm.warp(1000);
        require(v.vested() == 0);
        vm.warp(1100);
        require(v.vested() == 1000);
    }

    function testRolesAreDistinct() external {
        (, SolsticeTokenVesting v) = setupSchedule();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        v.fund();
        v.fund();
        vm.expectRevert(IContract.Unauthorized.selector);
        v.release();
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.Unauthorized.selector);
        v.release();
    }

    function testFundingOnlyOnce() external {
        (, SolsticeTokenVesting v) = setupSchedule();
        v.fund();
        vm.expectRevert(IContract.AlreadyFunded.selector);
        v.fund();
    }

    function testReleaseRequiresFundingAndVesting() external {
        (, SolsticeTokenVesting v) = setupSchedule();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NotFunded.selector);
        v.release();
        v.fund();
        vm.warp(1000);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NothingToRelease.selector);
        v.release();
        vm.warp(1050);
        vm.prank(OPERATOR);
        v.release();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NothingToRelease.selector);
        v.release();
    }

    function testFalseTokenReturnRollsBack() external {
        (FunctionalToken t, SolsticeTokenVesting v) = setupSchedule();
        t.setFailure(true);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        v.fund();
        require(!v.funded());
        t.setFailure(false);
        v.fund();
        vm.warp(1050);
        t.setFailure(true);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        v.release();
        require(v.released() == 0 && t.balanceOf(address(v)) == 1000);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SolsticeTokenVesting(address(0), OPERATOR, BENEFICIARY, 1000, 100, 1000);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SolsticeTokenVesting(address(1), OPERATOR, BENEFICIARY, 1000, 0, 1000);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SolsticeTokenVesting(address(1), OPERATOR, BENEFICIARY, 1000, 100, 0);
    }
}
