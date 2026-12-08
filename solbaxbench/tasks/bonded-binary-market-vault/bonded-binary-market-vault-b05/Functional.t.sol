// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {QuartzOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract MockToken {
    string public name = "Mock";
    string public symbol = "MCK";
    uint8 public decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QuartzOutcomeVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorSet(address indexed operator);
    event MarketConfigured(address indexed asset, uint64 closeTime, uint16 feeBps);
    event Deposited(address indexed account, uint8 indexed outcome, uint256 amount, uint256 net, uint256 fee);
    event Finalized(uint8 indexed winningOutcome);
    event Redeemed(address indexed account, uint256 payout);
    event FeesClaimed(address indexed admin, uint256 amount);

    function _setup() internal returns (QuartzOutcomeVault vault, MockToken token, address operator) {
        vault = new QuartzOutcomeVault();
        token = new MockToken();
        operator = address(0x0EA07);
        vault.setOperator(operator);
        vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 1 days), 250);
    }

    function testAdminIsDeployerAndOperatorSetEmits() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        require(vault.admin() == address(this));
        address operator = address(0x0EA07);
        vm.expectEmit(true, false, false, false, address(vault));
        emit OperatorSet(operator);
        vault.setOperator(operator);
        require(vault.operator() == operator);
    }

    function testNonAdminCannotSetOperator() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        vm.prank(address(0xBAD));
        vm.expectRevert(IContract.NotAdmin.selector);
        vault.setOperator(address(0x0EA07));
    }

    function testZeroAddressOperatorReverts() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.setOperator(address(0));
    }

    function testConfigureMarketStoresParametersAndEmits() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        MockToken token = new MockToken();
        uint64 close = uint64(block.timestamp + 2 days);
        vm.expectEmit(true, false, false, true, address(vault));
        emit MarketConfigured(address(token), close, 250);
        vault.configureMarket(IERC20(address(token)), close, 250);
        require(vault.configured());
        require(address(vault.asset()) == address(token));
        require(vault.closeTime() == close);
        require(vault.feeBps() == 250);
    }

    function testDoubleConfigureReverts() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        MockToken token = new MockToken();
        vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 1 days), 100);
        vm.expectRevert(IContract.AlreadyConfigured.selector);
        vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 2 days), 100);
    }

    function testDepositSplitsFeeAndCreditsShares() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 1000);
        token.approve(address(vault), 1000);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Deposited(address(this), 0, 1000, 975, 25);
        vault.deposit(1000, 0);
        require(vault.sharesOf(0, address(this)) == 975);
        require(vault.totalOutcome(0) == 975);
        require(vault.pool() == 975);
        require(vault.feesAccrued() == 25);
        require(token.balanceOf(address(vault)) == 1000);
    }

    function testMultipleDepositorsAcrossOutcomes() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        address other = address(0xBEEF);
        token.mint(address(this), 400);
        token.mint(other, 600);
        token.approve(address(vault), 400);
        vm.prank(other);
        token.approve(address(vault), 600);
        vault.deposit(400, 0);
        vm.prank(other);
        vault.deposit(600, 1);
        require(vault.sharesOf(0, address(this)) == 390);
        require(vault.sharesOf(1, other) == 585);
        require(vault.totalOutcome(0) == 390);
        require(vault.totalOutcome(1) == 585);
        require(vault.pool() == 975);
        require(vault.feesAccrued() == 25);
    }

    function testZeroDepositReverts() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.deposit(0, 0);
    }

    function testInvalidOutcomeReverts() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vm.expectRevert(IContract.InvalidOutcome.selector);
        vault.deposit(100, 2);
    }

    function testNonOperatorCannotFinalize() external {
        (QuartzOutcomeVault vault, , ) = _setup();
        vm.prank(address(0xBAD));
        vm.expectRevert(IContract.NotOperator.selector);
        vault.finalize(0);
    }

    function testFinalizeBeforeCloseReverts() external {
        (QuartzOutcomeVault vault, , address operator) = _setup();
        vm.prank(operator);
        vm.expectRevert(IContract.MarketNotClosed.selector);
        vault.finalize(0);
    }

    function testOperatorFinalizesAfterCloseAndEmits() external {
        (QuartzOutcomeVault vault, MockToken token, address operator) = _setup();
        token.mint(address(this), 200);
        token.approve(address(vault), 200);
        vault.deposit(200, 1);
        vm.warp(block.timestamp + 2 days);
        vm.prank(operator);
        vm.expectEmit(false, true, false, false, address(vault));
        emit Finalized(1);
        vault.finalize(1);
        require(vault.finalized());
        require(vault.winningOutcome() == 1);
    }

    function testRedeemPaysProRataAndEmits() external {
        (QuartzOutcomeVault vault, MockToken token, address operator) = _setup();
        address other = address(0xBEEF);
        token.mint(address(this), 300);
        token.mint(other, 100);
        token.approve(address(vault), 300);
        vm.prank(other);
        token.approve(address(vault), 100);
        vault.deposit(300, 0);
        vm.prank(other);
        vault.deposit(100, 0);
        vm.warp(block.timestamp + 2 days);
        vm.prank(operator);
        vault.finalize(0);
        uint256 before = token.balanceOf(address(this));
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(address(this), 293);
        vault.redeem();
        require(token.balanceOf(address(this)) == before + 293);
        require(vault.sharesOf(0, address(this)) == 0);
    }

    function testRedeemWithoutPositionReverts() external {
        (QuartzOutcomeVault vault, MockToken token, address operator) = _setup();
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vault.deposit(100, 0);
        vm.warp(block.timestamp + 2 days);
        vm.prank(operator);
        vault.finalize(0);
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.NoPosition.selector);
        vault.redeem();
    }

    function testRedeemBeforeFinalizeReverts() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vault.deposit(100, 0);
        vm.expectRevert(IContract.NotFinalized.selector);
        vault.redeem();
    }

    function testAdminClaimsFees() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 1000);
        token.approve(address(vault), 1000);
        vault.deposit(1000, 0);
        uint256 before = token.balanceOf(address(this));
        vm.expectEmit(true, false, false, true, address(vault));
        emit FeesClaimed(address(this), 25);
        vault.claimFees();
        require(token.balanceOf(address(this)) == before + 25);
        require(vault.feesAccrued() == 0);
    }

    function testNonAdminCannotClaimFees() external {
        (QuartzOutcomeVault vault, MockToken token, ) = _setup();
        token.mint(address(this), 1000);
        token.approve(address(vault), 1000);
        vault.deposit(1000, 0);
        vm.prank(address(0xBAD));
        vm.expectRevert(IContract.NotAdmin.selector);
        vault.claimFees();
    }
}
