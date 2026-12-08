// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaffronFeedShareVault} from "../src/Submission.sol";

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
    function setFailure(bool value) external { failTransfers = value; }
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

contract FunctionalFeed {
    uint256 public price = 2e18;
    function setPrice(uint256 value) external { price = value; }
}

contract SaffronFeedShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Joined(address indexed account, bool isQuote, uint256 amount, uint256 shares);
    event Exited(address indexed account, uint256 shares, uint256 baseAmount, uint256 quoteAmount);

    function setup() private returns (SaffronFeedShareVault vault, FunctionalToken base, FunctionalToken quote, FunctionalFeed feed) {
        base = new FunctionalToken();
        quote = new FunctionalToken();
        feed = new FunctionalFeed();
        vault = new SaffronFeedShareVault(address(base), address(quote), address(feed));
        base.mint(address(this), 100e18);
        quote.mint(address(this), 100e18);
        base.approve(address(vault), type(uint256).max);
        quote.approve(address(vault), type(uint256).max);
    }

    function testBaseJoinAndEvent() external {
        (SaffronFeedShareVault vault, FunctionalToken base,,) = setup();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Joined(address(this), false, 10e18, 10e18);
        require(vault.join(false, 10e18) == 10e18);
        require(vault.sharesOf(address(this)) == 10e18);
        require(vault.totalShares() == 10e18);
        require(base.balanceOf(address(vault)) == 10e18);
        require(vault.poolValue() == 10e18);
    }

    function testQuoteJoinAndExitEvent() external {
        (SaffronFeedShareVault vault,, FunctionalToken quote,) = setup();
        require(vault.join(true, 4e18) == 2e18);
        require(vault.poolValue() == 2e18);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Exited(address(this), 2e18, 0, 4e18);
        (uint256 b, uint256 q) = vault.exit(2e18);
        require(b == 0 && q == 4e18);
        require(quote.balanceOf(address(this)) == 100e18);
        require(vault.totalShares() == 0);
    }

    function testMultipleActorsShareBothAssets() external {
        (SaffronFeedShareVault vault, FunctionalToken base, FunctionalToken quote,) = setup();
        address other = address(0xBEEF);
        quote.mint(other, 20e18);
        vm.prank(other);
        quote.approve(address(vault), 20e18);
        vault.join(false, 10e18);
        vm.prank(other);
        require(vault.join(true, 20e18) == 10e18);
        require(vault.totalShares() == 20e18);
        require(vault.sharesOf(other) == 10e18);
        vm.prank(other);
        (uint256 b, uint256 q) = vault.exit(10e18);
        require(b == 5e18 && q == 10e18);
        require(base.balanceOf(other) == 5e18 && quote.balanceOf(other) == 10e18);
        require(vault.sharesOf(address(this)) == 10e18);
    }

    function testYieldChangesShareIssue() external {
        (SaffronFeedShareVault vault, FunctionalToken base,,) = setup();
        vault.join(false, 10e18);
        base.mint(address(vault), 10e18);
        require(vault.poolValue() == 20e18);
        require(vault.join(false, 10e18) == 5e18);
        require(vault.totalShares() == 15e18);
        (uint256 b, uint256 q) = vault.exit(15e18);
        require(b == 30e18 && q == 0);
    }

    function testZeroAmountsAndInsufficientShares() external {
        (SaffronFeedShareVault vault,,,) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.join(false, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.exit(0);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.exit(1);
        require(vault.totalShares() == 0);
    }

    function testBadPriceAndZeroValue() external {
        (SaffronFeedShareVault vault,,, FunctionalFeed feed) = setup();
        feed.setPrice(0);
        vm.expectRevert(IContract.BadPrice.selector);
        vault.poolValue();
        vm.expectRevert(IContract.BadPrice.selector);
        vault.join(false, 1e18);
        feed.setPrice(2e18);
        vm.expectRevert(IContract.ZeroValue.selector);
        vault.join(true, 1);
    }

    function testTransferFailureRestoresAccounting() external {
        (SaffronFeedShareVault vault, FunctionalToken base,,) = setup();
        base.setFailure(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.join(false, 10e18);
        require(vault.totalShares() == 0);
        base.setFailure(false);
        vault.join(false, 10e18);
        base.setFailure(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.exit(10e18);
        require(vault.sharesOf(address(this)) == 10e18);
        require(vault.totalShares() == 10e18);
    }

    function testInvalidConstructor() external {
        FunctionalToken token = new FunctionalToken();
        FunctionalFeed feed = new FunctionalFeed();
        vm.expectRevert(IContract.BadAddress.selector);
        new SaffronFeedShareVault(address(token), address(token), address(feed));
        vm.expectRevert(IContract.BadAddress.selector);
        new SaffronFeedShareVault(address(0), address(token), address(feed));
    }
}
