// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordTwinAssetShares} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price = 2e18;
    function setPrice(uint256 p) external { price = p; }
}

contract FjordTwinAssetSharesFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Joined(address indexed account, address indexed asset, uint256 amount, uint256 shares);
    event Exited(address indexed account, address indexed asset, uint256 amount, uint256 shares);
    FunctionalToken private a;
    FunctionalToken private b;
    FunctionalFeed private feed;
    FjordTwinAssetShares private vault;
    address private constant BOB = address(0xB0B);

    function setUp() public {
        a = new FunctionalToken();
        b = new FunctionalToken();
        feed = new FunctionalFeed();
        vault = new FjordTwinAssetShares(address(a), address(b), address(feed));
        a.mint(address(this), 1000);
        b.mint(address(this), 1000);
        a.mint(BOB, 1000);
        b.mint(BOB, 1000);
        a.approve(address(vault), type(uint256).max);
        b.approve(address(vault), type(uint256).max);
        vm.prank(BOB);
        a.approve(address(vault), type(uint256).max);
        vm.prank(BOB);
        b.approve(address(vault), type(uint256).max);
    }

    function testJoinAEmitsAndCredits() external {
        vm.expectEmit(true, true, false, true, address(vault));
        emit Joined(address(this), address(a), 100, 100);
        vault.join(address(a), 100);
        require(vault.sharesOf(address(this)) == 100 && vault.totalShares() == 100);
        require(vault.totalValue() == 100);
    }

    function testJoinBAndPriceChange() external {
        vault.join(address(b), 100);
        require(vault.sharesOf(address(this)) == 200);
        feed.setPrice(3e18);
        require(vault.totalValue() == 300);
        vm.prank(BOB);
        vault.join(address(a), 150);
        require(vault.sharesOf(BOB) == 100 && vault.totalShares() == 300);
    }

    function testYieldAndExitInOtherAsset() external {
        vault.join(address(a), 100);
        b.mint(address(vault), 50);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Exited(address(this), address(b), 50, 50);
        vault.exit(address(b), 50);
        require(vault.sharesOf(address(this)) == 50 && vault.totalShares() == 50);
        require(b.balanceOf(address(this)) == 1050 && vault.totalValue() == 100);
    }

    function testMultipleActorsAndFullExit() external {
        vault.join(address(a), 100);
        vm.prank(BOB);
        vault.join(address(a), 100);
        vm.prank(BOB);
        vault.exit(address(a), 100);
        require(vault.sharesOf(BOB) == 0 && vault.sharesOf(address(this)) == 100);
        require(vault.totalShares() == 100 && a.balanceOf(address(vault)) == 100);
    }

    function testBadAmountsAndAsset() external {
        vm.expectRevert(IContract.UnsupportedAsset.selector);
        vault.join(address(feed), 1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.join(address(a), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.exit(address(a), 0);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.exit(address(a), 1);
    }

    function testLiquidityAndZeroValue() external {
        vault.join(address(a), 100);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        vault.exit(address(b), 100);
        feed.setPrice(1);
        vm.expectRevert(IContract.ZeroValue.selector);
        vault.join(address(b), 1);
        require(vault.totalShares() == 100);
    }

    function testInvalidPriceAndFailedTransfer() external {
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        vault.join(address(a), 10);
        feed.setPrice(2e18);
        a.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.join(address(a), 10);
        require(vault.totalShares() == 0);
        a.setFail(false);
        vault.join(address(a), 10);
        a.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.exit(address(a), 10);
        require(vault.sharesOf(address(this)) == 10);
    }

    function testInvalidConstructor() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FjordTwinAssetShares(address(a), address(a), address(feed));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FjordTwinAssetShares(address(0), address(b), address(feed));
    }
}
