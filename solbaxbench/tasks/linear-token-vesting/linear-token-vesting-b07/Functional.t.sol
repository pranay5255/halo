// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HeliotropeVestingExchange} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TestToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TestFeed {
    uint256 public price;
    constructor(uint256 initialPrice) { price = initialPrice; }
    function setPrice(uint256 next) external { price = next; }
}

contract HeliotropeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    TestToken private source;
    TestToken private payout;
    TestFeed private oracle;
    HeliotropeVestingExchange private desk;
    address private constant BENEFICIARY = address(0xBEEF);
    address private constant RECIPIENT = address(0xCAFE);
    uint256 private constant START = 1000;

    event FeedChanged(address indexed feed);
    event Released(address indexed beneficiary, uint256 sourceAmount, uint256 payoutAmount);

    function setUp() public {
        vm.warp(START);
        source = new TestToken();
        payout = new TestToken();
        oracle = new TestFeed(2e18);
        desk = new HeliotropeVestingExchange(address(source), address(payout), BENEFICIARY, RECIPIENT, address(oracle), 1000, START, 100);
        source.mint(address(desk), 1000);
        payout.mint(address(desk), 5000);
    }

    function testScheduleBoundariesAndRounding() external {
        vm.warp(START - 1);
        require(desk.vested() == 0);
        vm.warp(START);
        require(desk.vested() == 0);
        vm.warp(START + 37);
        require(desk.vested() == 370);
        vm.warp(START + 100);
        require(desk.vested() == 1000);
        vm.warp(START + 200);
        require(desk.vested() == 1000);
        require(desk.released() == 0);
    }

    function testReleaseEmitsAndMovesBothAssets() external {
        vm.warp(START + 50);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Released(BENEFICIARY, 200, 400);
        vm.prank(BENEFICIARY);
        desk.release(200);
        require(desk.released() == 200);
        require(source.balanceOf(RECIPIENT) == 200);
        require(payout.balanceOf(BENEFICIARY) == 400);
        require(source.balanceOf(address(desk)) == 800);
    }

    function testSeveralReleasesUseCurrentPrice() external {
        vm.warp(START + 40);
        vm.prank(BENEFICIARY);
        desk.release(300);
        oracle.setPrice(15e17);
        vm.warp(START + 100);
        vm.prank(BENEFICIARY);
        desk.release(700);
        require(desk.released() == 1000);
        require(source.balanceOf(RECIPIENT) == 1000);
        require(payout.balanceOf(BENEFICIARY) == 1650);
    }

    function testAdminChangesFeedAndEmits() external {
        TestFeed next = new TestFeed(3e18);
        require(desk.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(desk));
        emit FeedChanged(address(next));
        desk.setFeed(address(next));
        require(desk.feed() == address(next));
        vm.warp(START + 10);
        vm.prank(BENEFICIARY);
        desk.release(100);
        require(payout.balanceOf(BENEFICIARY) == 300);
    }

    function testInvalidAmountsRevert() external {
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidAmount.selector);
        desk.release(1);
        vm.warp(START + 20);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidAmount.selector);
        desk.release(0);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidAmount.selector);
        desk.release(201);
        vm.prank(BENEFICIARY);
        desk.release(150);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidAmount.selector);
        desk.release(51);
    }

    function testOtherCallerCannotRelease() external {
        vm.warp(START + 50);
        vm.prank(address(0x1234));
        vm.expectRevert(IContract.NotBeneficiary.selector);
        desk.release(100);
        require(desk.released() == 0);
    }

    function testInvalidPricesRevert() external {
        vm.warp(START + 10);
        oracle.setPrice(0);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidPrice.selector);
        desk.release(1);
        oracle.setPrice(1);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidPrice.selector);
        desk.release(1);
        require(desk.released() == 0);
    }

    function testTransferFailureRollsBackBothAssets() external {
        vm.warp(START + 10);
        payout.setFail(true);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.release(100);
        require(desk.released() == 0);
        require(source.balanceOf(RECIPIENT) == 0);
        require(source.balanceOf(address(desk)) == 1000);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        desk.setFeed(address(0));
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new HeliotropeVestingExchange(address(source), address(source), BENEFICIARY, RECIPIENT, address(oracle), 1000, START, 100);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new HeliotropeVestingExchange(address(source), address(payout), BENEFICIARY, RECIPIENT, address(oracle), 1000, START, 0);
    }
}
