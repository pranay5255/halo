// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowbrookExitFund} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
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

contract WillowbrookFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Contributed(address indexed account, uint256 assets, uint256 shares);
    event AssetsRequested(address indexed account, uint256 assets);
    event RequestCancelled(address indexed account, uint256 assets);
    event RequestExecuted(address indexed account, uint256 assets, uint256 shares);

    function setupFund() private returns (FunctionalToken t, WillowbrookExitFund f) {
        t = new FunctionalToken();
        f = new WillowbrookExitFund(address(t));
        t.mint(address(this), 1000);
        t.approve(address(f), type(uint256).max);
    }

    function testContributionAndRequestEvents() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        require(f.token() == address(t));
        vm.expectEmit(true, false, false, true, address(f));
        emit Contributed(address(this), 100, 100);
        f.contribute(100);
        vm.expectEmit(true, false, false, true, address(f));
        emit AssetsRequested(address(this), 40);
        f.requestAssets(40);
        require(f.pendingAssets(address(this)) == 40);
        require(f.sharesOf(address(this)) == 100 && f.totalShares() == 100);
    }

    function testExecuteAfterYieldUsesCurrentBalance() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        f.contribute(100);
        f.requestAssets(30);
        t.mint(address(f), 50);
        vm.expectEmit(true, false, false, true, address(f));
        emit RequestExecuted(address(this), 30, 20);
        f.executeRequest();
        require(f.pendingAssets(address(this)) == 0);
        require(f.sharesOf(address(this)) == 80 && f.totalShares() == 80);
        require(t.balanceOf(address(f)) == 120);
        require(t.balanceOf(address(this)) == 930);
    }

    function testMultipleActorsAndProportionalIssuance() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        address other = address(0xBEEF);
        f.contribute(100);
        t.mint(address(f), 100);
        t.mint(other, 100);
        vm.prank(other);
        t.approve(address(f), 100);
        vm.prank(other);
        f.contribute(100);
        require(f.sharesOf(other) == 50 && f.sharesOf(address(this)) == 100);
        vm.prank(other);
        f.requestAssets(100);
        vm.prank(other);
        f.executeRequest();
        require(f.sharesOf(other) == 0 && f.totalShares() == 100);
        require(t.balanceOf(other) == 100 && t.balanceOf(address(f)) == 200);
    }

    function testCancelAndReplace() external {
        (, WillowbrookExitFund f) = setupFund();
        f.contribute(10);
        f.requestAssets(8);
        vm.expectEmit(true, false, false, true, address(f));
        emit RequestCancelled(address(this), 8);
        f.cancelRequest();
        require(f.pendingAssets(address(this)) == 0);
        f.requestAssets(10);
        f.executeRequest();
        require(f.totalShares() == 0);
    }

    function testZeroAndMissingRequestsRevert() external {
        (, WillowbrookExitFund f) = setupFund();
        vm.expectRevert(IContract.ZeroAmount.selector);
        f.contribute(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        f.requestAssets(0);
        vm.expectRevert(IContract.NoRequest.selector);
        f.cancelRequest();
        vm.expectRevert(IContract.NoRequest.selector);
        f.executeRequest();
        vm.expectRevert(IContract.InsufficientShares.selector);
        f.requestAssets(1);
    }

    function testDuplicateAndInsufficientAssets() external {
        (, WillowbrookExitFund f) = setupFund();
        f.contribute(10);
        f.requestAssets(11);
        vm.expectRevert(IContract.ExistingRequest.selector);
        f.requestAssets(1);
        vm.expectRevert(IContract.InsufficientAssets.selector);
        f.executeRequest();
        require(f.pendingAssets(address(this)) == 11);
        require(f.sharesOf(address(this)) == 10);
    }

    function testInsufficientSharesAndRequestPersists() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        address other = address(0xBEEF);
        f.contribute(10);
        t.mint(other, 10);
        vm.prank(other);
        t.approve(address(f), 10);
        vm.prank(other);
        f.contribute(10);
        f.requestAssets(11);
        vm.expectRevert(IContract.InsufficientShares.selector);
        f.executeRequest();
        require(f.pendingAssets(address(this)) == 11 && f.totalShares() == 20);
    }

    function testInvalidPoolAndZeroShares() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        t.mint(address(f), 1);
        vm.expectRevert(IContract.InvalidPool.selector);
        f.contribute(10);
        (FunctionalToken t2, WillowbrookExitFund f2) = setupFund();
        f2.contribute(10);
        t2.mint(address(f2), 100);
        vm.expectRevert(IContract.ZeroShares.selector);
        f2.contribute(1);
    }

    function testTransferFailureRollsBack() external {
        (FunctionalToken t, WillowbrookExitFund f) = setupFund();
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        f.contribute(10);
        require(f.totalShares() == 0);
        t.setFail(false);
        f.contribute(10);
        f.requestAssets(10);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        f.executeRequest();
        require(f.pendingAssets(address(this)) == 10 && f.sharesOf(address(this)) == 10);
    }

    function testZeroTokenReverts() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new WillowbrookExitFund(address(0));
    }
}
