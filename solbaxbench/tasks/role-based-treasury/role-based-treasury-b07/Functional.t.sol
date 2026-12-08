// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MistralConversionTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TestConversionToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(allowance[from][msg.sender] >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TestConversionFeed {
    uint256 private rate;
    function setPrice(uint256 value) external { rate = value; }
    function price() external view returns (uint256) { return rate; }
}

contract MistralConversionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OfficerSet(address indexed officer);
    event Converted(address indexed officer, address indexed recipient, uint256 amountIn, uint256 amountOut);

    address private constant OFFICER = address(0xA11CE);
    address private constant RECIPIENT = address(0xB0B);
    TestConversionToken private input;
    TestConversionToken private output;
    TestConversionFeed private feed;
    MistralConversionTreasury private treasury;

    function setUp() public {
        input = new TestConversionToken();
        output = new TestConversionToken();
        feed = new TestConversionFeed();
        treasury = new MistralConversionTreasury(address(input), address(output), address(feed));
        feed.setPrice(2e18);
        input.mint(OFFICER, 100);
        output.mint(address(treasury), 1000);
        vm.prank(OFFICER);
        input.approve(address(treasury), 100);
    }

    function testConfigurationAndOfficerEvent() external {
        require(treasury.admin() == address(this));
        require(treasury.officer() == address(0));
        require(treasury.inputToken() == address(input));
        require(treasury.outputToken() == address(output));
        require(treasury.priceFeed() == address(feed));
        vm.expectEmit(true, false, false, true, address(treasury));
        emit OfficerSet(OFFICER);
        treasury.setOfficer(OFFICER);
        require(treasury.officer() == OFFICER);
        treasury.setOfficer(address(0));
        require(treasury.officer() == address(0));
    }

    function testConversionEmitsAndMovesBothAssets() external {
        treasury.setOfficer(OFFICER);
        vm.expectEmit(true, true, false, true, address(treasury));
        emit Converted(OFFICER, RECIPIENT, 10, 20);
        vm.prank(OFFICER);
        uint256 result = treasury.convert(RECIPIENT, 10);
        require(result == 20);
        require(input.balanceOf(OFFICER) == 90);
        require(input.balanceOf(address(treasury)) == 10);
        require(output.balanceOf(RECIPIENT) == 20);
        require(output.balanceOf(address(treasury)) == 980);
    }

    function testPriceChangesAndRounding() external {
        treasury.setOfficer(OFFICER);
        feed.setPrice(15e17);
        vm.prank(OFFICER);
        require(treasury.convert(RECIPIENT, 3) == 4);
        feed.setPrice(3e18);
        vm.prank(OFFICER);
        require(treasury.convert(OFFICER, 2) == 6);
        require(output.balanceOf(RECIPIENT) == 4);
        require(output.balanceOf(OFFICER) == 6);
    }

    function testNonOfficerCannotConvert() external {
        treasury.setOfficer(OFFICER);
        vm.expectRevert(IContract.NotOfficer.selector);
        vm.prank(RECIPIENT);
        treasury.convert(RECIPIENT, 1);
    }

    function testInvalidConversionArguments() external {
        treasury.setOfficer(OFFICER);
        vm.expectRevert(IContract.InvalidAddress.selector);
        vm.prank(OFFICER);
        treasury.convert(address(0), 1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OFFICER);
        treasury.convert(RECIPIENT, 0);
        feed.setPrice(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OFFICER);
        treasury.convert(RECIPIENT, 1);
    }

    function testZeroPriceReverts() external {
        treasury.setOfficer(OFFICER);
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        vm.prank(OFFICER);
        treasury.convert(RECIPIENT, 1);
    }

    function testFalseOutputTransferRollsBackInput() external {
        treasury.setOfficer(OFFICER);
        output.setFailure(true);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        vm.prank(OFFICER);
        treasury.convert(RECIPIENT, 10);
        require(input.balanceOf(OFFICER) == 100);
        require(input.balanceOf(address(treasury)) == 0);
        require(input.allowance(OFFICER, address(treasury)) == 100);
    }

    function testFalseInputTransferReverts() external {
        treasury.setOfficer(OFFICER);
        input.setFailure(true);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        vm.prank(OFFICER);
        treasury.convert(RECIPIENT, 10);
        require(output.balanceOf(RECIPIENT) == 0);
    }

    function testInvalidConstructorAddresses() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MistralConversionTreasury(address(0), address(output), address(feed));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MistralConversionTreasury(address(input), address(input), address(feed));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MistralConversionTreasury(address(input), address(output), address(0));
    }
}
