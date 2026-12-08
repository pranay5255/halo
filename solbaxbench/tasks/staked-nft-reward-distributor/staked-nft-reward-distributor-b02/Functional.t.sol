// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FableStakeRewardDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalCollectible {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public approved;
    function mint(address to, uint256 id) external { require(ownerOf[id] == address(0)); ownerOf[id] = to; }
    function approve(address to, uint256 id) external { require(ownerOf[id] == msg.sender); approved[id] = to; }
    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from && to != address(0));
        require(msg.sender == from || approved[id] == msg.sender);
        ownerOf[id] = to;
        delete approved[id];
    }
}

contract FunctionalReward {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FableStakeRewardDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Staked(address indexed staker, uint256 indexed id);
    event Requested(address indexed staker, uint256 indexed id, uint256 amount);
    event Paid(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);

    FunctionalCollectible private nft;
    FunctionalReward private token;
    FableStakeRewardDesk private desk;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function setUp() public {
        vm.warp(1000);
        nft = new FunctionalCollectible();
        token = new FunctionalReward();
        desk = new FableStakeRewardDesk(address(nft), address(token), 3);
        token.mint(address(desk), 100000);
        nft.mint(ALICE, 1);
        nft.mint(BOB, 2);
        vm.prank(ALICE); nft.approve(address(desk), 1);
        vm.prank(BOB); nft.approve(address(desk), 2);
    }

    function testStakeRecordsAndEmits() external {
        vm.expectEmit(true, true, false, true, address(desk));
        emit Staked(ALICE, 1);
        vm.prank(ALICE); desk.stake(1);
        (address owner, uint256 checkpoint, uint256 pending, bool active) = desk.position(1);
        require(owner == ALICE && checkpoint == 1000 && pending == 0 && active);
        require(nft.ownerOf(1) == address(desk) && desk.rate() == 3);
    }

    function testRequestAndExecuteEvents() external {
        vm.prank(ALICE); desk.stake(1);
        vm.warp(1010);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Requested(ALICE, 1, 30);
        vm.prank(ALICE); desk.request(1);
        (address owner, uint256 checkpoint, uint256 pending, bool active) = desk.position(1);
        require(owner == ALICE && checkpoint == 1010 && pending == 30 && active);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Paid(ALICE, 1, 30);
        vm.prank(ALICE); desk.execute(1);
        require(token.balanceOf(ALICE) == 30);
        (, checkpoint, pending, active) = desk.position(1);
        require(checkpoint == 1010 && pending == 0 && active);
    }

    function testSeparateActorsAndContinuedAccrual() external {
        vm.prank(ALICE); desk.stake(1);
        vm.warp(1005);
        vm.prank(BOB); desk.stake(2);
        vm.warp(1010);
        vm.prank(ALICE); desk.request(1);
        vm.prank(BOB); desk.request(2);
        vm.warp(1014);
        vm.prank(ALICE); desk.execute(1);
        vm.prank(ALICE); desk.request(1);
        (, , uint256 alicePending, ) = desk.position(1);
        (, , uint256 bobPending, ) = desk.position(2);
        require(alicePending == 12 && bobPending == 15 && token.balanceOf(ALICE) == 30);
        vm.prank(BOB); desk.execute(2);
        require(token.balanceOf(BOB) == 15);
    }

    function testExitWithRewardAndRestake() external {
        vm.prank(ALICE); desk.stake(1);
        vm.warp(1007);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Requested(ALICE, 1, 21);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Unstaked(ALICE, 1);
        vm.prank(ALICE); desk.unstake(1);
        (address owner, uint256 checkpoint, uint256 pending, bool active) = desk.position(1);
        require(owner == ALICE && checkpoint == 1007 && pending == 21 && !active);
        require(nft.ownerOf(1) == ALICE);
        vm.expectRevert(IContract.AlreadyStaked.selector);
        vm.prank(ALICE); desk.stake(1);
        vm.prank(ALICE); desk.execute(1);
        (owner, checkpoint, pending, active) = desk.position(1);
        require(owner == address(0) && checkpoint == 0 && pending == 0 && !active);
        vm.prank(ALICE); nft.approve(address(desk), 1);
        vm.prank(ALICE); desk.stake(1);
        require(nft.ownerOf(1) == address(desk));
    }

    function testImmediateExitClearsRecord() external {
        vm.prank(ALICE); desk.stake(1);
        vm.prank(ALICE); desk.unstake(1);
        (address owner, uint256 checkpoint, uint256 pending, bool active) = desk.position(1);
        require(owner == address(0) && checkpoint == 0 && pending == 0 && !active);
        require(nft.ownerOf(1) == ALICE);
    }

    function testUnauthorizedAndDuplicateReverts() external {
        vm.prank(ALICE); desk.stake(1);
        vm.expectRevert(IContract.AlreadyStaked.selector);
        vm.prank(BOB); desk.stake(1);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(BOB); desk.request(1);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(BOB); desk.execute(1);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(BOB); desk.unstake(1);
    }

    function testZeroAndPendingReverts() external {
        vm.prank(ALICE); desk.stake(1);
        vm.expectRevert(IContract.NoReward.selector);
        vm.prank(ALICE); desk.request(1);
        vm.expectRevert(IContract.NoReward.selector);
        vm.prank(ALICE); desk.execute(1);
        vm.warp(1001);
        vm.prank(ALICE); desk.request(1);
        vm.expectRevert(IContract.PendingExists.selector);
        vm.prank(ALICE); desk.request(1);
        vm.expectRevert(IContract.PendingExists.selector);
        vm.prank(ALICE); desk.unstake(1);
    }

    function testInvalidConstructor() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new FableStakeRewardDesk(address(nft), address(token), 0);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new FableStakeRewardDesk(address(0), address(token), 3);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new FableStakeRewardDesk(address(nft), address(0), 3);
    }

    function testExitedPositionCannotUnstakeAgain() external {
        vm.prank(ALICE); desk.stake(1);
        vm.warp(1001);
        vm.prank(ALICE); desk.unstake(1);
        vm.expectRevert(IContract.PendingExists.selector);
        vm.prank(ALICE); desk.unstake(1);
    }
}
