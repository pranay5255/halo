// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GladeConversionSplitter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailTransfers(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[from] >= amount && allowance[from][msg.sender] >= amount);
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price;
    function setPrice(uint256 value) external { price = value; }
}

contract GladeConversionSplitterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Distributed(address indexed payer, uint256 inputAmount, uint256 price, uint256 outputAmount);

    FunctionalToken private input;
    FunctionalToken private output;
    FunctionalFeed private oracle;
    GladeConversionSplitter private splitter;
    address private constant FIRST = address(0x101);
    address private constant SECOND = address(0x102);
    address private constant THIRD = address(0x103);
    address private constant OTHER = address(0x104);

    function setUp() public {
        input = new FunctionalToken();
        output = new FunctionalToken();
        oracle = new FunctionalFeed();
        oracle.setPrice(2e18);
        splitter = new GladeConversionSplitter(address(input), address(output), address(oracle), FIRST, SECOND, THIRD);
        input.mint(address(this), 100);
        input.mint(OTHER, 100);
        output.mint(address(splitter), 1000);
        input.approve(address(splitter), 100);
        vm.prank(OTHER);
        input.approve(address(splitter), 100);
    }

    function testDistributionAndEvent() external {
        vm.expectEmit(true, false, false, true, address(splitter));
        emit Distributed(address(this), 5, 2e18, 10);
        splitter.distribute(5);
        require(input.balanceOf(address(this)) == 95 && input.balanceOf(address(splitter)) == 5);
        require(output.balanceOf(FIRST) == 3 && output.balanceOf(SECOND) == 3 && output.balanceOf(THIRD) == 4);
    }

    function testMultiplePayersAndChangedPrice() external {
        splitter.distribute(3);
        oracle.setPrice(3e18);
        vm.prank(OTHER);
        splitter.distribute(4);
        require(input.balanceOf(address(splitter)) == 7 && input.balanceOf(OTHER) == 96);
        require(output.balanceOf(FIRST) == 6 && output.balanceOf(SECOND) == 6 && output.balanceOf(THIRD) == 6);
    }

    function testSmallOutputGoesToThird() external {
        oracle.setPrice(1e18);
        splitter.distribute(2);
        require(output.balanceOf(FIRST) == 0 && output.balanceOf(SECOND) == 0 && output.balanceOf(THIRD) == 2);
    }

    function testConfigurationGetters() external view {
        require(splitter.tokenIn() == address(input) && splitter.tokenOut() == address(output));
        require(splitter.feed() == address(oracle));
        require(splitter.recipient(0) == FIRST && splitter.recipient(1) == SECOND && splitter.recipient(2) == THIRD);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new GladeConversionSplitter(address(input), address(input), address(oracle), FIRST, SECOND, THIRD);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new GladeConversionSplitter(address(input), address(output), address(oracle), FIRST, FIRST, THIRD);
    }

    function testInvalidIndex() external {
        vm.expectRevert(IContract.InvalidIndex.selector);
        splitter.recipient(3);
    }

    function testZeroAmount() external {
        vm.expectRevert(IContract.ZeroAmount.selector);
        splitter.distribute(0);
    }

    function testInvalidPriceAndZeroOutput() external {
        oracle.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        splitter.distribute(1);
        oracle.setPrice(1);
        vm.expectRevert(IContract.ZeroOutput.selector);
        splitter.distribute(1);
        require(input.balanceOf(address(splitter)) == 0);
    }

    function testOutputFalseRollsBackInput() external {
        output.setFailTransfers(true);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        splitter.distribute(5);
        require(input.balanceOf(address(this)) == 100 && input.balanceOf(address(splitter)) == 0);
    }
}
