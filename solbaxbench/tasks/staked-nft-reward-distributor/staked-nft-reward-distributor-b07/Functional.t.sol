// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CitrineCollectibleExchange} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
    function expectRevert(bytes4) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}

contract FunctionalCollection {
    mapping(uint256 => address) public owner;
    function mint(address to, uint256 id) external { owner[id] = to; }
    function transferFrom(address from, address to, uint256 id) external {
        require(owner[id] == from && (msg.sender == from || msg.sender == address(exchange)));
        owner[id] = to;
    }
    CitrineCollectibleExchange private exchange;
    function setExchange(CitrineCollectibleExchange e) external { exchange = e; }
}

contract FunctionalToken {
    mapping(address => uint256) public balance;
    bool public fail;
    function mint(address to, uint256 amount) external { balance[to] += amount; }
    function setFail(bool f) external { fail = f; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        require(balance[msg.sender] >= amount);
        balance[msg.sender] -= amount;
        balance[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price = 2e18;
    function setPrice(uint256 p) external { price = p; }
}

contract CitrineFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Staked(address indexed account, uint256 indexed id);
    event Credited(address indexed account, uint256 indexed id, uint256 amount);
    event Exited(address indexed account, uint256 indexed id);
    event Redeemed(address indexed account, uint256 quoteAmount, uint256 tokenAmount);
    FunctionalCollection private nft;
    FunctionalToken private token;
    FunctionalFeed private feed;
    CitrineCollectibleExchange private desk;

    function setUp() external {
        vm.warp(100);
        nft = new FunctionalCollection();
        token = new FunctionalToken();
        feed = new FunctionalFeed();
        desk = new CitrineCollectibleExchange(address(nft), address(token), address(feed));
        nft.setExchange(desk);
        token.mint(address(desk), 10000);
    }

    function testStakeAndCheckpointEvents() external {
        nft.mint(address(this), 7);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Staked(address(this), 7);
        desk.stake(7);
        require(desk.stakerOf(7) == address(this) && desk.since(7) == 100);
        vm.warp(110);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Credited(address(this), 7, 10);
        desk.checkpoint(7);
        require(desk.creditOf(address(this)) == 10 && desk.since(7) == 110);
    }

    function testExitReturnsCollectibleAndCredits() external {
        nft.mint(address(this), 8);
        desk.stake(8);
        vm.warp(105);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Credited(address(this), 8, 5);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Exited(address(this), 8);
        desk.exit(8);
        require(nft.owner(8) == address(this));
        require(desk.stakerOf(8) == address(0) && desk.since(8) == 0);
        require(desk.creditOf(address(this)) == 5);
    }

    function testRedeemUsesCurrentPriceAndRoundsDown() external {
        nft.mint(address(this), 9);
        desk.stake(9);
        vm.warp(103);
        desk.checkpoint(9);
        feed.setPrice(15e17);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Redeemed(address(this), 3, 4);
        desk.redeem();
        require(token.balance(address(this)) == 4 && desk.creditOf(address(this)) == 0);
    }

    function testMultipleActorsAndCollectibles() external {
        address other = address(0xBEEF);
        nft.mint(address(this), 1);
        nft.mint(other, 2);
        desk.stake(1);
        vm.warp(102);
        vm.prank(other);
        desk.stake(2);
        vm.warp(107);
        desk.checkpoint(1);
        vm.prank(other);
        desk.exit(2);
        require(desk.creditOf(address(this)) == 7 && desk.creditOf(other) == 5);
        vm.prank(other);
        desk.redeem();
        require(token.balance(other) == 10 && desk.creditOf(address(this)) == 7);
    }

    function testDuplicateAndWrongStakerRevert() external {
        nft.mint(address(this), 1);
        desk.stake(1);
        vm.expectRevert(IContract.AlreadyStaked.selector);
        desk.stake(1);
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.NotStaker.selector);
        desk.checkpoint(1);
        vm.expectRevert(IContract.NotStaker.selector);
        desk.exit(99);
    }

    function testRedeemErrorsPreserveCredit() external {
        vm.expectRevert(IContract.NoCredit.selector);
        desk.redeem();
        nft.mint(address(this), 3);
        desk.stake(3);
        vm.warp(104);
        desk.checkpoint(3);
        feed.setPrice(0);
        vm.expectRevert(IContract.BadPrice.selector);
        desk.redeem();
        feed.setPrice(1e18);
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.redeem();
        require(desk.creditOf(address(this)) == 4);
    }

    function testZeroAddressConstructor() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new CitrineCollectibleExchange(address(0), address(token), address(feed));
        vm.expectRevert(IContract.ZeroAddress.selector);
        new CitrineCollectibleExchange(address(nft), address(0), address(feed));
        vm.expectRevert(IContract.ZeroAddress.selector);
        new CitrineCollectibleExchange(address(nft), address(token), address(0));
    }

    function testZeroRoundedPayoutAndRepeatedCheckpoint() external {
        nft.mint(address(this), 4);
        desk.stake(4);
        desk.checkpoint(4);
        vm.warp(101);
        desk.checkpoint(4);
        feed.setPrice(1);
        desk.redeem();
        require(desk.creditOf(address(this)) == 0 && token.balance(address(this)) == 0);
    }

    function testExitBatchReturnsEachCollectible() external {
        FunctionalCollection nft = new FunctionalCollection();
        FunctionalToken token = new FunctionalToken();
        FunctionalFeed feed = new FunctionalFeed();
        CitrineCollectibleExchange desk = new CitrineCollectibleExchange(address(nft), address(token), address(feed));
        nft.setExchange(desk);
        token.mint(address(desk), 1e18);
        nft.mint(address(this), 21);
        nft.mint(address(this), 22);
        desk.stake(21);
        desk.stake(22);
        vm.warp(block.timestamp + 5);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 21;
        ids[1] = 22;
        desk.exitBatch(ids);
        require(nft.owner(21) == address(this) && nft.owner(22) == address(this));
        require(desk.stakerOf(21) == address(0) && desk.stakerOf(22) == address(0));
    }
}
