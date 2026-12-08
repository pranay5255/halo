// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornGalleryStaking} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TestCollectible {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public approved;

    function mint(address to, uint256 id) external {
        require(ownerOf[id] == address(0));
        ownerOf[id] = to;
    }

    function approve(address spender, uint256 id) external {
        require(ownerOf[id] == msg.sender);
        approved[id] = spender;
    }

    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from && to != address(0));
        require(msg.sender == from || approved[id] == msg.sender);
        ownerOf[id] = to;
        delete approved[id];
    }
}

contract ThornGalleryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0xB0B);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xBEEF);

    event OperatorSet(address indexed operator);
    event Funded(uint256 amount);
    event Staked(address indexed staker, uint256 indexed id);
    event Allocated(uint256 indexed id, uint256 amount);
    event Claimed(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);

    function setup() private returns (TestCollectible token, ThornGalleryStaking vault) {
        token = new TestCollectible();
        vault = new ThornGalleryStaking(address(token), OPERATOR);
    }

    function stakeFor(TestCollectible token, ThornGalleryStaking vault, address owner, uint256 id) private {
        token.mint(owner, id);
        vm.prank(owner);
        token.approve(address(vault), id);
        vm.prank(owner);
        vault.stake(id);
    }

    function testInitialStateAndOperatorChange() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        require(vault.admin() == address(this));
        require(vault.operator() == OPERATOR);
        require(vault.collection() == address(token));
        require(vault.budget() == 0 && vault.stakerOf(8) == address(0) && vault.rewardOf(8) == 0);
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorSet(BOB);
        vault.setOperator(BOB);
        require(vault.operator() == BOB);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.allocate(8, 1);
    }

    function testStakeAndUnstakeEvents() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        token.mint(ALICE, 7);
        vm.prank(ALICE);
        token.approve(address(vault), 7);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Staked(ALICE, 7);
        vm.prank(ALICE);
        vault.stake(7);
        require(token.ownerOf(7) == address(vault) && vault.stakerOf(7) == ALICE);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Unstaked(ALICE, 7);
        vm.prank(ALICE);
        vault.unstake(7);
        require(token.ownerOf(7) == ALICE && vault.stakerOf(7) == address(0));
    }

    function testFundAllocateAndClaimEvents() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        stakeFor(token, vault, ALICE, 3);
        vm.deal(address(this), 3 ether);
        vm.expectEmit(false, false, false, true, address(vault));
        emit Funded(3 ether);
        vault.fund{value: 3 ether}();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Allocated(3, 2 ether);
        vm.prank(OPERATOR);
        vault.allocate(3, 2 ether);
        require(vault.budget() == 1 ether && vault.rewardOf(3) == 2 ether);
        uint256 beforeBalance = ALICE.balance;
        vm.expectEmit(true, true, false, true, address(vault));
        emit Claimed(ALICE, 3, 2 ether);
        vm.prank(ALICE);
        vault.claim(3);
        require(ALICE.balance == beforeBalance + 2 ether);
        require(vault.rewardOf(3) == 0 && vault.budget() == 1 ether);
    }

    function testMultipleOwnersAndAccumulatedAllocations() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        stakeFor(token, vault, ALICE, 1);
        stakeFor(token, vault, BOB, 2);
        vm.deal(address(this), 5 ether);
        vault.fund{value: 5 ether}();
        vm.prank(OPERATOR);
        vault.allocate(1, 1 ether);
        vm.prank(OPERATOR);
        vault.allocate(1, 2 ether);
        vm.prank(OPERATOR);
        vault.allocate(2, 2 ether);
        vm.prank(ALICE);
        vault.claim(1);
        require(vault.rewardOf(1) == 0 && vault.rewardOf(2) == 2 ether);
        require(vault.stakerOf(1) == ALICE && vault.stakerOf(2) == BOB);
        vm.prank(BOB);
        vault.claim(2);
        require(vault.budget() == 0 && address(vault).balance == 0);
    }

    function testRoleAndAddressChecks() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        vm.expectRevert(IContract.BadAddress.selector);
        new ThornGalleryStaking(address(0), OPERATOR);
        vm.expectRevert(IContract.BadAddress.selector);
        new ThornGalleryStaking(address(token), address(0));
        vm.expectRevert(IContract.BadAddress.selector);
        vault.setOperator(address(0));
        vm.prank(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setOperator(BOB);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.fund();
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.allocate(1, 1);
    }

    function testAllocationBoundaryChecks() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.fund();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NotStaked.selector);
        vault.allocate(1, 0);
        stakeFor(token, vault, ALICE, 1);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.allocate(1, 0);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InsufficientBudget.selector);
        vault.allocate(1, 1);
        vm.prank(ALICE);
        vm.expectRevert(IContract.AlreadyStaked.selector);
        vault.stake(1);
    }

    function testClaimAndUnstakeChecks() external {
        (TestCollectible token, ThornGalleryStaking vault) = setup();
        vm.expectRevert(IContract.NotStaked.selector);
        vault.claim(1);
        vm.expectRevert(IContract.NotStaked.selector);
        vault.unstake(1);
        stakeFor(token, vault, ALICE, 1);
        vm.prank(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.claim(1);
        vm.prank(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.unstake(1);
        vm.prank(ALICE);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.claim(1);
        vm.deal(address(this), 1 ether);
        vault.fund{value: 1 ether}();
        vm.prank(OPERATOR);
        vault.allocate(1, 1 ether);
        vm.prank(ALICE);
        vm.expectRevert(IContract.RewardPending.selector);
        vault.unstake(1);
        require(vault.rewardOf(1) == 1 ether && token.ownerOf(1) == address(vault));
    }
}
