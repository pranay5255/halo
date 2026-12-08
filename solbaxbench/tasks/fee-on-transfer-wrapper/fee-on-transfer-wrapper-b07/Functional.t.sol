// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FlintExchangeWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public feeBps;
    bool public rejectTransfers;

    constructor(uint256 fee_) { feeBps = fee_; }
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setReject(bool value) external { rejectTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (rejectTransfers) return false;
        _move(msg.sender, to, amount);
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (rejectTransfers) return false;
        allowance[from][msg.sender] -= amount;
        _move(from, to, amount);
        return true;
    }
    function _move(address from, address to, uint256 amount) private {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount * feeBps / 10000;
    }
}

contract FunctionalFeed {
    uint256 public price;
    constructor(uint256 value) { price = value; }
    function setPrice(uint256 value) external { price = value; }
}

contract FlintExchangeWrapperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Wrapped(address indexed account, uint256 requested, uint256 received, uint256 price, uint256 units);
    event Redeemed(address indexed account, uint256 units);

    function setup() private returns (FunctionalToken input, FunctionalToken output, FunctionalFeed feed, FlintExchangeWrapper wrapper) {
        input = new FunctionalToken(1000);
        output = new FunctionalToken(0);
        feed = new FunctionalFeed(2e18);
        wrapper = new FlintExchangeWrapper(address(input), address(output), address(feed));
        input.mint(address(this), 1000);
        input.approve(address(wrapper), 1000);
        output.mint(address(wrapper), 1000);
    }

    function testWrapMeasuresFeeAndEmits() external {
        (FunctionalToken input,,, FlintExchangeWrapper wrapper) = setup();
        vm.expectEmit(true, false, false, true, address(wrapper));
        emit Wrapped(address(this), 100, 90, 2e18, 180);
        wrapper.wrap(100);
        require(wrapper.unitsOf(address(this)) == 180);
        require(wrapper.totalUnits() == 180);
        require(input.balanceOf(address(wrapper)) == 90);
    }

    function testRedeemAndEvent() external {
        (, FunctionalToken output,, FlintExchangeWrapper wrapper) = setup();
        wrapper.wrap(100);
        vm.expectEmit(true, false, false, true, address(wrapper));
        emit Redeemed(address(this), 70);
        wrapper.redeem(70);
        require(output.balanceOf(address(this)) == 70);
        require(wrapper.unitsOf(address(this)) == 110 && wrapper.totalUnits() == 110);
    }

    function testMultipleAccountsAndChangingPrice() external {
        (FunctionalToken input,, FunctionalFeed feed, FlintExchangeWrapper wrapper) = setup();
        address other = address(0xBEEF);
        input.mint(other, 100);
        vm.prank(other);
        input.approve(address(wrapper), 100);
        wrapper.wrap(100);
        feed.setPrice(1e18);
        vm.prank(other);
        wrapper.wrap(100);
        require(wrapper.unitsOf(address(this)) == 180);
        require(wrapper.unitsOf(other) == 90);
        require(wrapper.totalUnits() == 270);
        vm.prank(other);
        wrapper.redeem(90);
        require(wrapper.unitsOf(other) == 0 && wrapper.totalUnits() == 180);
    }

    function testRoundingDown() external {
        (,, FunctionalFeed feed, FlintExchangeWrapper wrapper) = setup();
        feed.setPrice(15e17);
        wrapper.wrap(3);
        require(wrapper.unitsOf(address(this)) == 4);
    }

    function testZeroAndInsufficientAmounts() external {
        (,,, FlintExchangeWrapper wrapper) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        wrapper.wrap(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        wrapper.redeem(0);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        wrapper.redeem(1);
    }

    function testInvalidPriceAndZeroUnits() external {
        (FunctionalToken input,, FunctionalFeed feed, FlintExchangeWrapper wrapper) = setup();
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        wrapper.wrap(100);
        feed.setPrice(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        wrapper.wrap(100);
        require(input.balanceOf(address(wrapper)) == 0);
        require(wrapper.totalUnits() == 0);
    }

    function testDepositTokenFalseReturn() external {
        (FunctionalToken input,,, FlintExchangeWrapper wrapper) = setup();
        input.setReject(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        wrapper.wrap(100);
        require(wrapper.totalUnits() == 0);
    }

    function testInvalidConfiguration() external {
        FunctionalToken token = new FunctionalToken(0);
        FunctionalFeed feed = new FunctionalFeed(1e18);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new FlintExchangeWrapper(address(token), address(token), address(feed));
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new FlintExchangeWrapper(address(0), address(token), address(feed));
    }
}
