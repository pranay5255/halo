// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornwoodConversionClock} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract ClockToken {
    mapping(address => uint256) public balanceOf;
    bool public failing;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailing(bool value) external { failing = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failing) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ClockFeed {
    uint256 public price;
    function setPrice(uint256 value) external { price = value; }
}

contract ThornwoodConversionClockFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    ClockToken private input;
    ClockToken private output;
    ClockFeed private oracle;
    ThornwoodConversionClock private clock;
    address private constant DESTINATION = address(0xD357);
    address private constant RECIPIENT = address(0xBEEF);
    address private constant KEEPER = address(0xCAFE);
    uint256 private constant WAIT = 100;

    event Scheduled(uint256 amount, address indexed recipient, uint256 readyAt);
    event Cancelled();
    event Executed(uint256 amount, address indexed recipient, uint256 outputAmount, uint256 price);

    function setUp() public {
        input = new ClockToken();
        output = new ClockToken();
        oracle = new ClockFeed();
        oracle.setPrice(2e18);
        clock = new ThornwoodConversionClock(address(input), address(output), address(oracle), DESTINATION, WAIT);
        input.mint(address(clock), 1000);
        output.mint(address(clock), 2000);
    }

    function testConfigurationAndInitialPending() external view {
        require(clock.admin() == address(this));
        require(clock.inputAsset() == address(input));
        require(clock.outputAsset() == address(output));
        require(clock.feed() == address(oracle));
        require(clock.inputRecipient() == DESTINATION);
        require(clock.delay() == WAIT);
        (uint256 amount, address recipient, uint256 readyAt) = clock.pending();
        require(amount == 0 && recipient == address(0) && readyAt == 0);
    }

    function testScheduleEmitsAndStores() external {
        uint256 readyAt = block.timestamp + WAIT;
        vm.expectEmit(true, false, false, true, address(clock));
        emit Scheduled(100, RECIPIENT, readyAt);
        clock.schedule(100, RECIPIENT);
        (uint256 amount, address recipient, uint256 storedTime) = clock.pending();
        require(amount == 100 && recipient == RECIPIENT && storedTime == readyAt);
    }

    function testExecuteByAnotherAccountUsesCurrentPrice() external {
        clock.schedule(100, RECIPIENT);
        oracle.setPrice(3e18);
        vm.warp(block.timestamp + WAIT);
        vm.expectEmit(true, false, false, true, address(clock));
        emit Executed(100, RECIPIENT, 300, 3e18);
        vm.prank(KEEPER);
        clock.execute();
        require(input.balanceOf(DESTINATION) == 100);
        require(output.balanceOf(RECIPIENT) == 300);
        require(input.balanceOf(address(clock)) == 900);
        require(output.balanceOf(address(clock)) == 1700);
        (uint256 amount, address recipient, uint256 readyAt) = clock.pending();
        require(amount == 0 && recipient == address(0) && readyAt == 0);
    }

    function testCancelAndReschedule() external {
        clock.schedule(100, RECIPIENT);
        vm.expectEmit(false, false, false, false, address(clock));
        emit Cancelled();
        clock.cancel();
        (uint256 amount, address recipient, uint256 readyAt) = clock.pending();
        require(amount == 0 && recipient == address(0) && readyAt == 0);
        clock.schedule(50, KEEPER);
        (amount, recipient, readyAt) = clock.pending();
        require(amount == 50 && recipient == KEEPER && readyAt == block.timestamp + WAIT);
    }

    function testInvalidAndDuplicateSchedule() external {
        vm.expectRevert(IContract.InvalidOperation.selector);
        clock.schedule(0, RECIPIENT);
        vm.expectRevert(IContract.InvalidOperation.selector);
        clock.schedule(1, address(0));
        clock.schedule(1, RECIPIENT);
        vm.expectRevert(IContract.AlreadyPending.selector);
        clock.schedule(2, KEEPER);
    }

    function testEmptyAndEarlyExecution() external {
        vm.expectRevert(IContract.NothingPending.selector);
        clock.execute();
        vm.expectRevert(IContract.NothingPending.selector);
        clock.cancel();
        clock.schedule(10, RECIPIENT);
        vm.warp(block.timestamp + WAIT - 1);
        vm.expectRevert(IContract.TooEarly.selector);
        clock.execute();
    }

    function testInvalidPriceAndRounding() external {
        clock.schedule(1, RECIPIENT);
        vm.warp(block.timestamp + WAIT);
        oracle.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        clock.execute();
        oracle.setPrice(5e17);
        vm.expectRevert(IContract.InvalidPrice.selector);
        clock.execute();
        oracle.setPrice(15e17);
        clock.execute();
        require(output.balanceOf(RECIPIENT) == 1);
    }

    function testTransferFailurePreservesPendingAndBalances() external {
        clock.schedule(100, RECIPIENT);
        vm.warp(block.timestamp + WAIT);
        output.setFailing(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        clock.execute();
        require(input.balanceOf(DESTINATION) == 0);
        require(input.balanceOf(address(clock)) == 1000);
        (uint256 amount, address recipient, uint256 readyAt) = clock.pending();
        require(amount == 100 && recipient == RECIPIENT && readyAt == block.timestamp);
        output.setFailing(false);
        clock.execute();
        require(output.balanceOf(RECIPIENT) == 200);
    }

    function testUnauthorizedCancel() external {
        clock.schedule(10, RECIPIENT);
        vm.prank(KEEPER);
        vm.expectRevert(IContract.NotAdmin.selector);
        clock.cancel();
    }

    function testInvalidConstructor() external {
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new ThornwoodConversionClock(address(input), address(input), address(oracle), DESTINATION, WAIT);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new ThornwoodConversionClock(address(input), address(output), address(oracle), DESTINATION, 0);
    }
}
